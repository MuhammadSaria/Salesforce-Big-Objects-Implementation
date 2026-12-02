/**
 * Handles dynamic field-level filtering for the archive pipeline.
 * Supports AND, OR, and custom logic like '(1 AND 2) OR 3'.
 *
 * Security: field names are validated against Schema.describe();
 * values use typed bind variables with Database.*WithBinds().
 */
public with sharing class ArchiveFilterService {
    static final Integer MAX_CONDITIONS = 20;

    // ── Inner classes ──────────────────────────────────────────

    /** One user-defined filter condition (field + operator + value). */
    public class FilterCondition {
        @AuraEnabled public String fieldName;   // API name, e.g. 'StageName'
        @AuraEnabled public String operator;    // equals, notEquals, contains, startsWith,
                                                // greaterThan, lessThan, greaterOrEqual, lessOrEqual,
                                                // in, notIn, isNull, isNotNull
        @AuraEnabled public String value;       // single value  –or–  comma-separated for 'in'/'notIn'
        @AuraEnabled public List<String> values; // optional pre-split values for comma-safe 'in'/'notIn'
        @AuraEnabled public String fieldType;   // Schema DisplayType name, e.g. STRING, PICKLIST, DATE …
    }

    /** Wraps the list of conditions together with the join logic. */
    public class FilterConfig {
        @AuraEnabled public List<FilterCondition> conditions = new List<FilterCondition>();
        @AuraEnabled public String logic = 'AND'; // 'AND', 'OR', or custom e.g. '(1 AND 2) OR 3'
    }

    /** Describes one filterable field for the LWC UI. */
    public class FieldInfo implements Comparable {
        @AuraEnabled public String label;
        @AuraEnabled public String value;      // API name
        @AuraEnabled public String dataType;   // Schema DisplayType name
        @AuraEnabled public List<PickOption> picklistValues;

        public Integer compareTo(Object other) {
            return label.compareTo(((FieldInfo) other).label);
        }
    }

    public class PickOption {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        public PickOption(String l, String v) { label = l; value = v; }
    }

    // ── Public API ─────────────────────────────────────────────

    /**
     * Returns every accessible, filterable field on the given object,
     * including picklist values where applicable.
     */
    public static List<FieldInfo> getFilterableFields(String objectName) {
        Schema.DescribeSObjectResult d = ArchiveService.describe(objectName);
        List<FieldInfo> fields = new List<FieldInfo>();

        for (Schema.SObjectField sf : d.fields.getMap().values()) {
            Schema.DescribeFieldResult fd = sf.getDescribe();
            if (!fd.isAccessible() || !fd.isFilterable() || !isSupportedType(fd.getType())) {
                continue;
            }
            Schema.DisplayType dt = fd.getType();

            FieldInfo fi = new FieldInfo();
            fi.label = fd.getLabel();
            fi.value = fd.getName();
            fi.dataType = dt.name();

            if (dt == Schema.DisplayType.PICKLIST) {
                fi.picklistValues = new List<PickOption>();
                for (Schema.PicklistEntry pe : fd.getPicklistValues()) {
                    if (pe.isActive()) {
                        fi.picklistValues.add(new PickOption(pe.getLabel(), pe.getValue()));
                    }
                }
            }
            fields.add(fi);
        }
        fields.sort();
        return fields;
    }

    /**
     * Builds a parenthesized WHERE condition expression (without a leading 'AND')
     * from user filters. Populates {@code bindMap} with concrete typed bind values.
     * Returns an empty string when there are no conditions.
     */
    public static String buildConditionExpression(
        String objectName,
        FilterConfig config,
        Map<String, Object> bindMap
    ) {
        if (config == null || config.conditions == null || config.conditions.isEmpty()) {
            return '';
        }
        if (config.conditions.size() > MAX_CONDITIONS) {
            throw new ArchiveService.ArchiveException(
                'Use at most ' + MAX_CONDITIONS + ' filter conditions.'
            );
        }

        Schema.DescribeSObjectResult d = ArchiveService.describe(objectName);
        Map<String, Schema.SObjectField> fieldMap = d.fields.getMap();

        Map<Integer, String> clauseMap = new Map<Integer, String>();

        for (Integer i = 0; i < config.conditions.size(); i++) {
            FilterCondition fc = config.conditions[i];
            Integer idx = i + 1; // 1-based for user-facing logic

            // ── Security: validate field against the Schema ──
            if (fc == null || String.isBlank(fc.fieldName)) {
                throw new ArchiveService.ArchiveException('Every filter needs a field.');
            }
            String lowerField = fc.fieldName.toLowerCase();
            if (!fieldMap.containsKey(lowerField)) {
                throw new ArchiveService.ArchiveException('Invalid filter field: ' + fc.fieldName);
            }
            Schema.DescribeFieldResult fd = fieldMap.get(lowerField).getDescribe();
            if (!fd.isAccessible() || !fd.isFilterable() || !isSupportedType(fd.getType())) {
                throw new ArchiveService.ArchiveException('Field cannot be filtered: ' + fd.getName());
            }

            String bindKey = 'fv' + idx;
            String clause = buildSingleClause(
                fd.getName(), fc.operator, fc.value, fc.values, fd.getType(), bindKey, bindMap
            );
            clauseMap.put(idx, clause);
        }

        // ── Join with the requested logic ──
        String logic = String.isBlank(config.logic) ? 'AND' : config.logic.trim().toUpperCase();
        String combined;

        if (logic == 'AND' || logic == 'OR') {
            List<String> parts = new List<String>();
            for (Integer k = 1; k <= clauseMap.size(); k++) {
                parts.add(clauseMap.get(k));
            }
            combined = String.join(parts, ' ' + logic + ' ');
        } else {
            // Custom logic, e.g. '(1 AND 2) OR 3'
            combined = applyCustomLogic(logic, clauseMap);
        }

        return '(' + combined + ')';
    }

    /**
     * Builds a WHERE-clause fragment (with the leading ' AND (…)') from user
     * filters. All bind-variable values are placed into {@code bindMap} so the
     * caller can pass them to Database.*WithBinds().
     *
     * Returns an empty string when there are no conditions.
     */
    public static String buildWhereClause(
        String objectName,
        FilterConfig config,
        Map<String, Object> bindMap
    ) {
        String expr = buildConditionExpression(objectName, config, bindMap);
        return String.isBlank(expr) ? '' : ' AND ' + expr;
    }

    /**
     * Deserialises a JSON string into a FilterConfig. Returns an empty config
     * when the input is blank.
     */
    public static FilterConfig deserialize(String json) {
        if (String.isBlank(json)) {
            return new FilterConfig();
        }
        FilterConfig cfg = (FilterConfig) System.JSON.deserialize(json, FilterConfig.class);
        if (cfg == null) {
            return new FilterConfig();
        }
        if (cfg.conditions == null) {
            cfg.conditions = new List<FilterCondition>();
        }
        return cfg;
    }

    // ── Private helpers ────────────────────────────────────────

    private static String buildSingleClause(
        String fieldName, String op, String rawValue, List<String> rawValues,
        Schema.DisplayType dt, String bindKey, Map<String, Object> bindMap
    ) {
        if (!isSupportedType(dt)) {
            throw new ArchiveService.ArchiveException('Unsupported filter field type: ' + dt.name());
        }

        if (String.isBlank(op)) {
            throw new ArchiveService.ArchiveException('Select an operator for ' + fieldName + '.');
        }

        // LIKE patterns are bound and wildcards are escaped so user input cannot alter matching.
        if (op == 'contains') {
            requireStringType(fieldName, dt);
            requireValue(fieldName, rawValue);
            bindMap.put(bindKey, '%' + escapeLike(rawValue) + '%');
            return fieldName + ' LIKE :' + bindKey;
        }
        if (op == 'startsWith') {
            requireStringType(fieldName, dt);
            requireValue(fieldName, rawValue);
            bindMap.put(bindKey, escapeLike(rawValue) + '%');
            return fieldName + ' LIKE :' + bindKey;
        }

        Set<String> validOperators = operatorsFor(dt);
        if (!validOperators.contains(op)) {
            throw new ArchiveService.ArchiveException(
                'Operator ' + op + ' is not supported for ' + fieldName + '.'
            );
        }

        // Null-check operators (no value needed; validated against allowed operators per type)
        if (op == 'isNull')    return fieldName + ' = NULL';
        if (op == 'isNotNull') return fieldName + ' != NULL';

        if (op == 'in' || op == 'notIn') {
            List<String> parts = new List<String>();
            if (rawValues != null && !rawValues.isEmpty()) {
                for (String value : rawValues) {
                    String trimmed = value == null ? '' : value.trim();
                    requireValue(fieldName, trimmed);
                    parts.add(trimmed);
                }
            } else {
                if (String.isBlank(rawValue)) {
                    throw new ArchiveService.ArchiveException('Enter values for ' + fieldName + '.');
                }
                for (String value : rawValue.split(',')) {
                    String trimmed = value == null ? '' : value.trim();
                    requireValue(fieldName, trimmed);
                    parts.add(trimmed);
                }
            }
            bindMap.put(bindKey, castTypedList(fieldName, parts, dt));
            return fieldName + (op == 'in' ? ' IN :' : ' NOT IN :') + bindKey;
        }

        requireValue(fieldName, rawValue);
        bindMap.put(bindKey, castValue(fieldName, rawValue.trim(), dt));

        switch on op {
            when 'equals'         { return fieldName + ' = :'  + bindKey; }
            when 'notEquals'      { return fieldName + ' != :' + bindKey; }
            when 'greaterThan'    { return fieldName + ' > :'  + bindKey; }
            when 'lessThan'       { return fieldName + ' < :'  + bindKey; }
            when 'greaterOrEqual' { return fieldName + ' >= :' + bindKey; }
            when 'lessOrEqual'    { return fieldName + ' <= :' + bindKey; }
            when else             { throw new ArchiveService.ArchiveException('Unsupported filter operator: ' + op); }
        }
    }

    /**
     * Database.*WithBinds requires concrete typed collections (List<String>, List<Decimal>, etc.)
     * for IN / NOT IN binds; a generic Set<Object> fails at runtime with Invalid bind expression type.
     */
    private static Object castTypedList(String fieldName, List<String> rawValues, Schema.DisplayType dt) {
        switch on dt {
            when DOUBLE, CURRENCY, PERCENT {
                List<Decimal> out = new List<Decimal>();
                for (String v : rawValues) {
                    out.add((Decimal) castValue(fieldName, v, dt));
                }
                return out;
            }
            when INTEGER {
                List<Integer> out = new List<Integer>();
                for (String v : rawValues) {
                    out.add((Integer) castValue(fieldName, v, dt));
                }
                return out;
            }
            when LONG {
                List<Long> out = new List<Long>();
                for (String v : rawValues) {
                    out.add((Long) castValue(fieldName, v, dt));
                }
                return out;
            }
            when BOOLEAN {
                List<Boolean> out = new List<Boolean>();
                for (String v : rawValues) {
                    out.add((Boolean) castValue(fieldName, v, dt));
                }
                return out;
            }
            when DATE {
                List<Date> out = new List<Date>();
                for (String v : rawValues) {
                    out.add((Date) castValue(fieldName, v, dt));
                }
                return out;
            }
            when DATETIME {
                List<Datetime> out = new List<Datetime>();
                for (String v : rawValues) {
                    out.add((Datetime) castValue(fieldName, v, dt));
                }
                return out;
            }
            when REFERENCE, ID {
                List<Id> out = new List<Id>();
                for (String v : rawValues) {
                    out.add((Id) castValue(fieldName, v, dt));
                }
                return out;
            }
            when else {
                return new List<String>(rawValues);
            }
        }
    }

    private static Object castValue(String fieldName, String raw, Schema.DisplayType dt) {
        try {
            switch on dt {
                when DOUBLE, CURRENCY, PERCENT { return Decimal.valueOf(raw); }
                when INTEGER                    { return Integer.valueOf(raw); }
                when LONG                       { return Long.valueOf(raw); }
                when BOOLEAN                    {
                    String lower = raw.toLowerCase();
                    if (lower != 'true' && lower != 'false') {
                        throw new ArchiveService.ArchiveException('Enter true or false for ' + fieldName + '.');
                    }
                    return lower == 'true';
                }
                when DATE                       { return Date.valueOf(raw); }
                when DATETIME                   { return parseDatetime(raw); }
                when REFERENCE, ID              { return Id.valueOf(raw); }
                when else                       { return raw; }
            }
        } catch (ArchiveService.ArchiveException e) {
            throw e;
        } catch (Exception e) {
            throw new ArchiveService.ArchiveException('Invalid value "' + raw + '" for ' + fieldName + '.');
        }
    }

    private static Datetime parseDatetime(String raw) {
        if (raw.contains('T')) {
            try {
                return (Datetime) JSON.deserialize('"' + raw + '"', Datetime.class);
            } catch (Exception e) {
                // fall through to GMT normalization below
            }
        }
        String normalized = raw.replace('T', ' ').replace('Z', '');
        if (normalized.length() == 16) {
            normalized += ':00';
        }
        Integer fraction = normalized.indexOf('.');
        if (fraction >= 0) {
            normalized = normalized.substring(0, fraction);
        }
        return Datetime.valueOfGmt(normalized);
    }

    private static String escapeLike(String raw) {
        return raw.replace('\\', '\\\\').replace('%', '\\%').replace('_', '\\_');
    }

    private static Boolean isSupportedType(Schema.DisplayType dt) {
        return operatorsFor(dt).size() > 0;
    }

    private static Set<String> operatorsFor(Schema.DisplayType dt) {
        switch on dt {
            when STRING, TEXTAREA, EMAIL, PHONE, URL, PICKLIST, COMBOBOX {
                return new Set<String>{
                    'equals', 'notEquals', 'contains', 'startsWith', 'in', 'notIn', 'isNull', 'isNotNull'
                };
            }
            when DOUBLE, CURRENCY, PERCENT, INTEGER, LONG, DATE, DATETIME {
                return new Set<String>{
                    'equals', 'notEquals', 'greaterThan', 'lessThan', 'greaterOrEqual', 'lessOrEqual',
                    'in', 'notIn', 'isNull', 'isNotNull'
                };
            }
            when BOOLEAN {
                return new Set<String>{ 'equals', 'notEquals' };
            }
            when REFERENCE, ID {
                return new Set<String>{ 'equals', 'notEquals', 'in', 'notIn', 'isNull', 'isNotNull' };
            }
            when else {
                return new Set<String>();
            }
        }
    }

    private static void requireStringType(String fieldName, Schema.DisplayType dt) {
        if (dt != Schema.DisplayType.STRING && dt != Schema.DisplayType.TEXTAREA
            && dt != Schema.DisplayType.EMAIL && dt != Schema.DisplayType.PHONE
            && dt != Schema.DisplayType.URL && dt != Schema.DisplayType.PICKLIST
            && dt != Schema.DisplayType.COMBOBOX) {
            throw new ArchiveService.ArchiveException('Text matching is not supported for ' + fieldName + '.');
        }
    }

    private static void requireValue(String fieldName, String value) {
        if (String.isBlank(value)) {
            throw new ArchiveService.ArchiveException('Enter a value for ' + fieldName + '.');
        }
    }

    /**
     * Strictly tokenizes and validates a custom-logic expression such as '(1 AND 2) OR 3',
     * then substitutes each condition number with its SOQL clause.
     */
    private static String applyCustomLogic(String logic, Map<Integer, String> clauseMap) {
        List<String> tokens = new List<String>();
        Pattern tokenPattern = Pattern.compile('\\s*(?:(\\(|\\))|\\b(AND|OR|NOT|\\d+)\\b|(\\S+))\\s*');
        Matcher m = tokenPattern.matcher(logic.toUpperCase());

        while (m.find()) {
            if (m.group(3) != null) {
                throw new ArchiveService.ArchiveException(
                    'Invalid token "' + m.group(3) + '" in filter logic. '
                    + 'Use only condition numbers, AND, OR, NOT, and parentheses.'
                );
            }
            String tok = m.group(1) != null ? m.group(1) : m.group(2);
            tokens.add(tok);
        }

        if (tokens.isEmpty()) {
            throw new ArchiveService.ArchiveException('Enter valid filter logic, for example (1 OR 2) AND 3.');
        }

        Integer depth = 0;
        Boolean expectOperand = true;
        Boolean prevWasNot = false;
        Set<Integer> referenced = new Set<Integer>();
        List<String> out = new List<String>();

        for (String tok : tokens) {
            if (expectOperand) {
                if (tok == '(') {
                    depth++;
                    prevWasNot = false;
                    out.add('(');
                } else if (tok == 'NOT') {
                    if (prevWasNot) {
                        throw new ArchiveService.ArchiveException('Cannot repeat NOT consecutively in filter logic.');
                    }
                    prevWasNot = true;
                    out.add('NOT');
                } else if (Pattern.matches('\\d+', tok)) {
                    Integer idx = Integer.valueOf(tok);
                    if (!clauseMap.containsKey(idx)) {
                        throw new ArchiveService.ArchiveException(
                            'Filter logic references condition #' + idx
                            + ', but only ' + clauseMap.size() + ' condition(s) exist.'
                        );
                    }
                    referenced.add(idx);
                    prevWasNot = false;
                    out.add(clauseMap.get(idx));
                    expectOperand = false;
                } else {
                    throw new ArchiveService.ArchiveException(
                        'Unexpected "' + tok + '" in filter logic. Expected a condition number or "(".'
                    );
                }
            } else {
                prevWasNot = false;
                if (tok == ')') {
                    depth--;
                    if (depth < 0) {
                        throw new ArchiveService.ArchiveException('Unmatched ")" in filter logic.');
                    }
                    out.add(')');
                } else if (tok == 'AND' || tok == 'OR') {
                    out.add(tok);
                    expectOperand = true;
                } else {
                    throw new ArchiveService.ArchiveException(
                        'Unexpected "' + tok + '" in filter logic. Expected AND, OR, or ")".'
                    );
                }
            }
        }

        if (depth != 0) {
            throw new ArchiveService.ArchiveException('Unclosed "(" in filter logic.');
        }
        if (expectOperand) {
            throw new ArchiveService.ArchiveException('Filter logic cannot end with an operator.');
        }
        List<String> missing = new List<String>();
        for (Integer idx : clauseMap.keySet()) {
            if (!referenced.contains(idx)) {
                missing.add('#' + idx);
            }
        }
        if (!missing.isEmpty()) {
            throw new ArchiveService.ArchiveException(
                'Filter logic must reference all conditions. Missing: ' + String.join(missing, ', ') + '.'
            );
        }

        return String.join(out, ' ');
    }
}
