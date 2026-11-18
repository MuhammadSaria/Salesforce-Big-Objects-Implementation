/**
 * Shared helpers for the generic Big Object archive tool.
 */
public with sharing class ArchiveService {
    public class ArchiveException extends Exception {}

    public static final Decimal KB_PER_RECORD = 2;
    public static final Integer MAX_JSON_LENGTH = 32000;

    @TestVisible static Set<String> allowedOverride;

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

    /** Short human-readable label for a record: first of Subject, Name, Title, Description. */
    public static String summaryOf(Map<String, Object> populated) {
        for (String k : SUMMARY_FIELDS) {
            if (populated.get(k) != null) {
                return String.valueOf(populated.get(k)).abbreviate(255);
            }
        }
        return '';
    }

    public static String selectClause(String objName) {
        Schema.DescribeSObjectResult d = describe(objName);
        return 'SELECT ' + String.join(archiveFields(objName), ',') + ' FROM ' + d.getName();
    }

    public static Datetime startOf(Date d) {
        return Datetime.newInstance(d.year(), d.month(), d.day());
    }

    /** First instant AFTER the given day (exclusive upper bound). */
    public static Datetime endExclusive(Date d) {
        return startOf(d.addDays(1));
    }

    public static Integer countRecords(String objName, Date fromD, Date toD) {
        String name = describe(objName).getName();
        Datetime fromDt = startOf(fromD);
        Datetime toDtExcl = endExclusive(toD);
        return Database.countQuery(
            'SELECT COUNT() FROM ' + name + ' WHERE CreatedDate >= :fromDt AND CreatedDate < :toDtExcl'
        );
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
}
