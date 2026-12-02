/**
 * Shared helpers for the generic Big Object archive tool.
 */
public with sharing class ArchiveService {
    public class ArchiveException extends Exception {}

    public static final Decimal KB_PER_RECORD = 2;
    public static final Integer MAX_JSON_LENGTH = maxJsonLength();
    static final Set<String> UNSAFE_BLOB_OBJECTS = new Set<String>{ 'attachment', 'document', 'contentversion' };

    @TestVisible static Set<String> allowedOverride;

    public static Integer maxJsonLength() {
        return Math.max(32000, Archive_Record__b.Data__c.getDescribe().getLength() - 72);
    }

    /** Enforces Archive Admin object CRUD before destructive or admin actions. */
    public static void requireArchiveAdmin() {
        if (!Schema.sObjectType.Archive_Job__c.isCreateable()
            || !Schema.sObjectType.Archive_Job__c.isUpdateable()
            || !Schema.sObjectType.Archive_Record__b.isCreateable()
            || !Schema.sObjectType.Archive_Record__b.isDeletable()) {
            throw new ArchiveException('You do not have Archive Admin permissions to perform this action.');
        }
    }

    /** Ensures the object can be safely archived and later restored. */
    public static void validateArchivableForWrite(Schema.DescribeSObjectResult d) {
        if (UNSAFE_BLOB_OBJECTS.contains(d.getName().toLowerCase())) {
            throw new ArchiveException(
                d.getName() + ' cannot be archived because binary file bodies (BASE64) are not stored in Big Objects.'
            );
        }
        Schema.SObjectField legacyF = d.fields.getMap().get(ArchiveRestoreService.LEGACY_FIELD.toLowerCase());
        if (legacyF == null || !legacyF.getDescribe().isCreateable() || !legacyF.getDescribe().isUpdateable()) {
            throw new ArchiveException(
                d.getName() + ' cannot be archived because it has no writable '
                + ArchiveRestoreService.LEGACY_FIELD + ' External ID field for restore.'
            );
        }
    }

    /** Lower-cased API names from Archivable_Object__mdt. */
    public static Set<String> allowedObjects() {
        if (allowedOverride != null) {
            return allowedOverride;
        }
        Set<String> names = new Set<String>();
        for (Archivable_Object__mdt m : [SELECT API_Name__c FROM Archivable_Object__mdt WHERE API_Name__c != NULL]) {
            names.add(m.API_Name__c.toLowerCase());
        }
        return names;
    }

    /** Validates the object against the allow-list and returns its describe. */
    public static Schema.DescribeSObjectResult describe(String objName) {
        if (String.isBlank(objName) || !allowedObjects().contains(objName.toLowerCase())) {
            throw new ArchiveException('Object is not enabled for archiving: ' + objName);
        }
        Schema.SObjectType t = Schema.getGlobalDescribe().get(objName);
        if (t == null) {
            throw new ArchiveException('Unknown object: ' + objName);
        }
        Schema.DescribeSObjectResult d = t.getDescribe();
        if (!d.isAccessible() || !d.isQueryable()) {
            throw new ArchiveException('You do not have access to ' + objName);
        }
        return d;
    }

    /** Readable, non-compound, non-blob fields of the object. */
    public static List<String> archiveFields(String objName) {
        List<String> fields = new List<String>();
        for (Schema.SObjectField sf : describe(objName).fields.getMap().values()) {
            Schema.DescribeFieldResult fd = sf.getDescribe();
            Schema.DisplayType t = fd.getType();
            if (!fd.isAccessible() || t == Schema.DisplayType.ADDRESS
                || t == Schema.DisplayType.LOCATION || t == Schema.DisplayType.BASE64) {
                continue;
            }
            fields.add(fd.getName());
        }
        return fields;
    }

    static final Set<String> NON_PARENT_TYPES = new Set<String>{ 'User', 'Group', 'RecordType', 'Profile' };
    static final List<String> SUMMARY_FIELDS = new List<String>{ 'Subject', 'Name', 'Title', 'Description' };
    static Map<String, List<String>> parentFieldCache = new Map<String, List<String>>();

    /**
     * Lookup fields that can point to a "parent" worth finding children by
     * (owners, record types and similar housekeeping lookups are ignored).
     */
    public static List<String> parentRefFields(String objName) {
        Schema.DescribeSObjectResult d = describe(objName);
        String key = d.getName();
        if (!parentFieldCache.containsKey(key)) {
            List<String> out = new List<String>();
            for (Schema.SObjectField sf : d.fields.getMap().values()) {
                Schema.DescribeFieldResult fd = sf.getDescribe();
                if (fd.getType() != Schema.DisplayType.REFERENCE || !fd.isAccessible()) {
                    continue;
                }
                for (Schema.SObjectType rt : fd.getReferenceTo()) {
                    if (!NON_PARENT_TYPES.contains(rt.getDescribe().getName())) {
                        out.add(fd.getName());
                        break;
                    }
                }
            }
            parentFieldCache.put(key, out);
        }
        return parentFieldCache.get(key);
    }

    /** Short human-readable label, with the key business date for Opportunities and recurring donations. */
    public static String summaryOf(String objName, Map<String, Object> populated) {
        String summary = '';
        for (String k : SUMMARY_FIELDS) {
            if (populated.get(k) != null) {
                summary = String.valueOf(populated.get(k)).abbreviate(255);
                break;
            }
        }
        if (objName.equalsIgnoreCase('Opportunity') && populated.get('CloseDate') != null) {
            return appendSummaryDate(summary, 'Close Date', populated.get('CloseDate'));
        }
        if (objName.equalsIgnoreCase('npe03__Recurring_Donation__c')
            && populated.get('npe03__Date_Established__c') != null) {
            return appendSummaryDate(summary, 'Date Established', populated.get('npe03__Date_Established__c'));
        }
        return summary;
    }

    static String appendSummaryDate(String summary, String label, Object dateValue) {
        String dateText = String.valueOf(dateValue);
        if (dateText.length() > 10) {
            dateText = dateText.substring(0, 10);
        }
        String suffix = (String.isBlank(summary) ? '' : ' | ') + label + ': ' + dateText;
        if (String.isBlank(summary)) {
            return suffix.abbreviate(255);
        }
        Integer summaryLength = 255 - suffix.length();
        return summary.abbreviate(summaryLength) + suffix;
    }

    public static String selectClause(String objName) {
        Schema.DescribeSObjectResult d = describe(objName);
        return 'SELECT ' + String.join(archiveFields(objName), ',') + ' FROM ' + d.getName();
    }

    public static Boolean isActivityObject(String objName) {
        return objName != null && (objName.equalsIgnoreCase('Task') || objName.equalsIgnoreCase('Event'));
    }

    public static String activityNotDeletedClause(String objName, Boolean hasWhere) {
        return isActivityObject(objName) ? ((hasWhere ? ' AND ' : ' WHERE ') + 'IsDeleted = false') : '';
    }

    public static String allRowsClause(String objName) {
        return isActivityObject(objName) ? ' ALL ROWS' : '';
    }

    public static Datetime startOf(Date d) {
        return Datetime.newInstanceGmt(d.year(), d.month(), d.day());
    }

    /** First instant AFTER the given day (exclusive upper bound). */
    public static Datetime endExclusive(Date d) {
        return startOf(d.addDays(1));
    }

    /** Last millisecond of the given day in GMT (23:59:59.999). */
    public static Datetime endInclusive(Date d) {
        return Datetime.newInstance(endExclusive(d).getTime() - 1);
    }

    public static Integer countRecords(String objName, Date fromD, Date toD) {
        String name = describe(objName).getName();
        Datetime fromDt = startOf(fromD);
        Datetime toDtExcl = endExclusive(toD);
        return Database.countQuery(
            'SELECT COUNT() FROM ' + name + ' WHERE CreatedDate >= :fromDt AND CreatedDate < :toDtExcl'
            + activityNotDeletedClause(name, true) + allRowsClause(name)
        );
    }

    /** Validates optional date bounds together with optional dynamic filters. */
    public static void validateCriteria(Date fromD, Date toD, ArchiveFilterService.FilterConfig config) {
        if ((fromD == null) != (toD == null)) {
            throw new ArchiveException('Please select both From and To dates, or leave both blank.');
        }
        if (fromD != null && fromD > toD) {
            throw new ArchiveException('From date cannot be after To date.');
        }
        Boolean hasFilters = config != null && config.conditions != null && !config.conditions.isEmpty();
        if (fromD == null && !hasFilters) {
            throw new ArchiveException('Select a Created Date range or add at least one filter.');
        }
    }

    /** Builds a combined WHERE clause (including leading WHERE) for optional dates + dynamic filters. */
    public static String buildFullWhere(
        String objName, Date fromD, Date toD,
        ArchiveFilterService.FilterConfig config, Map<String, Object> bindMap
    ) {
        validateCriteria(fromD, toD, config);
        List<String> predicates = new List<String>();
        if (fromD != null && toD != null) {
            bindMap.put('fromDt', startOf(fromD));
            bindMap.put('toDtExcl', endExclusive(toD));
            predicates.add('CreatedDate >= :fromDt AND CreatedDate < :toDtExcl');
        }
        String filterExpr = ArchiveFilterService.buildConditionExpression(objName, config, bindMap);
        if (!String.isBlank(filterExpr)) {
            predicates.add(filterExpr);
        }
        return ' WHERE ' + String.join(predicates, ' AND ');
    }

    /** Count with optional date range and dynamic field-level filters. */
    public static Integer countRecordsFiltered(
        String objName, Date fromD, Date toD,
        ArchiveFilterService.FilterConfig filterConfig
    ) {
        String name = describe(objName).getName();
        Map<String, Object> bindMap = new Map<String, Object>();
        String whereClause = buildFullWhere(objName, fromD, toD, filterConfig, bindMap);
        String q = 'SELECT COUNT() FROM ' + name + whereClause
            + activityNotDeletedClause(name, true) + allRowsClause(name);
        try {
            return Database.countQueryWithBinds(q, bindMap, AccessLevel.USER_MODE);
        } catch (QueryException e) {
            throw friendlyQueryException(e);
        }
    }

    /** Returns up to {@code maxRows} sample matching records for pre-archive confirmation. */
    public static List<SObject> previewRecordsFiltered(
        String objName, Date fromD, Date toD,
        ArchiveFilterService.FilterConfig filterConfig, Integer maxRows
    ) {
        Schema.DescribeSObjectResult d = describe(objName);
        Map<String, Schema.SObjectField> fmap = d.fields.getMap();
        List<String> cols = new List<String>{ 'Id', 'CreatedDate' };
        for (String candidate : SUMMARY_FIELDS) {
            Schema.SObjectField sf = fmap.get(candidate.toLowerCase());
            if (sf != null && sf.getDescribe().isAccessible()) {
                cols.add(sf.getDescribe().getName());
            }
        }
        Map<String, Object> bindMap = new Map<String, Object>();
        String whereClause = buildFullWhere(objName, fromD, toD, filterConfig, bindMap);
        String q = 'SELECT ' + String.join(cols, ',') + ' FROM ' + d.getName()
            + whereClause + activityNotDeletedClause(d.getName(), true)
            + ' ORDER BY CreatedDate, Id LIMIT ' + maxRows + allRowsClause(d.getName());
        try {
            return Database.queryWithBinds(q, bindMap, AccessLevel.USER_MODE);
        } catch (QueryException e) {
            throw friendlyQueryException(e);
        }
    }

    /** Build a QueryLocator with optional dates and dynamic filters for batch processing. */
    public static Database.QueryLocator getFilteredQueryLocator(
        String objName, Date fromD, Date toD, String filtersJson, String fieldList
    ) {
        ArchiveFilterService.FilterConfig config = ArchiveFilterService.deserialize(filtersJson);
        Map<String, Object> bindMap = new Map<String, Object>();
        String whereClause = buildFullWhere(objName, fromD, toD, config, bindMap);
        String q = fieldList + whereClause + activityNotDeletedClause(objName, true)
            + allRowsClause(objName);
        try {
            return Database.getQueryLocatorWithBinds(q, bindMap, AccessLevel.USER_MODE);
        } catch (QueryException e) {
            throw friendlyQueryException(e);
        }
    }

    public static ArchiveException friendlyQueryException(QueryException e) {
        String msg = e.getMessage();
        if (msg != null && (msg.containsIgnoreCase('non-selective') || msg.containsIgnoreCase('selective'))) {
            return new ArchiveException(
                'This filter is too broad for Salesforce on a large object (non-selective query). '
                + 'Add a Created Date range or an indexed field filter (such as OwnerId, RecordTypeId, or an External ID) to narrow the query.'
            );
        }
        return new ArchiveException(msg);
    }

    public static Decimal estimateMb(Integer recordCount) {
        return ((recordCount * KB_PER_RECORD) / 1024).setScale(2);
    }

    public static void updateJob(Id jobId, Map<String, Object> values) {
        Archive_Job__c j = new Archive_Job__c(Id = jobId);
        for (String f : values.keySet()) {
            j.put(f, values.get(f));
        }
        update j;
    }

    public static String appendLog(String existing, String line) {
        String r = (String.isBlank(existing) ? '' : existing + '\n') + line;
        return r.length() > 30000 ? r.substring(0, 30000) : r;
    }

    public static String batchFailureSummary(Id asyncJobId) {
        if (asyncJobId == null || Test.isRunningTest()) {
            return null;
        }
        List<AsyncApexJob> jobs = [
            SELECT NumberOfErrors, ExtendedStatus
            FROM AsyncApexJob WHERE Id = :asyncJobId LIMIT 1
        ];
        if (jobs.isEmpty() || jobs[0].NumberOfErrors == null || jobs[0].NumberOfErrors == 0) {
            return null;
        }
        AsyncApexJob j = jobs[0];
        return 'Batch encountered ' + j.NumberOfErrors + ' unhandled chunk error(s)'
            + (String.isBlank(j.ExtendedStatus) ? '' : ': ' + j.ExtendedStatus);
    }

    public static String mergedJobLog(Id jobId, String newEntries) {
        List<Archive_Job__c> jobs = [SELECT Error_Log__c FROM Archive_Job__c WHERE Id = :jobId LIMIT 1];
        String existing = jobs.isEmpty() ? null : jobs[0].Error_Log__c;
        if (String.isBlank(newEntries)) {
            return existing;
        }
        return appendLog(existing, newEntries);
    }
}
