/**
 * Thin wrapper over the Big Objects so tests can swap it out
 * (Big Object writes are committed immediately and never roll back).
 */
public virtual with sharing class ArchiveStore {
    @TestVisible public static ArchiveStore instance = new ArchiveStore();

    /** Returns one entry per row: null = success, otherwise the error message. */
    public virtual List<String> write(List<Archive_Record__b> rows) {
        return insertRows(rows);
    }

    /** Parent-lookup rows (Archive_Link__b), same result convention as write(). */
    public virtual List<String> writeLinks(List<Archive_Link__b> rows) {
        return insertRows(rows);
    }

    /** Index-ordered read: Object_Name__c = x AND Created_Date__c range. */
    public virtual List<Archive_Record__b> read(String objName, Datetime fromDt, Datetime toDt, Integer maxRows) {
        return [
            SELECT Record_Id__c, Created_Date__c, Data__c, Job_Id__c
            FROM Archive_Record__b
            WHERE Object_Name__c = :objName
              AND Created_Date__c >= :fromDt
              AND Created_Date__c <= :toDt
            LIMIT :maxRows
        ];
    }

    /**
     * Archived children of one parent record. Index order: Parent_Id__c, then (optionally)
     * Object_Name__c, then Created_Date__c. The date range is only applied together with an object.
     */
    public virtual List<Archive_Link__b> readLinks(
        String parentId, String objName, Datetime fromDt, Datetime toDt, Integer maxRows
    ) {
        if (String.isBlank(objName)) {
            return [
                SELECT Object_Name__c, Created_Date__c, Record_Id__c, Summary__c, Job_Id__c
                FROM Archive_Link__b
                WHERE Parent_Id__c = :parentId
                LIMIT :maxRows
            ];
        }
        if (fromDt == null || toDt == null) {
            return [
                SELECT Object_Name__c, Created_Date__c, Record_Id__c, Summary__c, Job_Id__c
                FROM Archive_Link__b
                WHERE Parent_Id__c = :parentId AND Object_Name__c = :objName
                LIMIT :maxRows
            ];
        }
        return [
            SELECT Object_Name__c, Created_Date__c, Record_Id__c, Summary__c, Job_Id__c
            FROM Archive_Link__b
            WHERE Parent_Id__c = :parentId AND Object_Name__c = :objName
              AND Created_Date__c >= :fromDt AND Created_Date__c <= :toDt
            LIMIT :maxRows
        ];
    }

    /**
     * Permanently removes archive rows. Each row must carry ALL index fields
     * (Object_Name__c, Created_Date__c, Record_Id__c). Same result convention as write().
     */
    public virtual List<String> deleteRows(List<Archive_Record__b> rows) {
        return removeRows(rows);
    }

    /** Permanently removes parent-link rows. Each row must carry all four index fields. */
    public virtual List<String> deleteLinks(List<Archive_Link__b> rows) {
        return removeRows(rows);
    }

    private static List<String> removeRows(List<SObject> rows) {
        List<String> errors = new List<String>();
        try {
            List<Database.DeleteResult> results = Database.deleteImmediate(rows);
            for (Database.DeleteResult r : results) {
                errors.add(r.isSuccess() ? null : r.getErrors()[0].getMessage());
            }
        } catch (Exception e) {
            errors.clear();
            for (Integer i = 0; i < rows.size(); i++) {
                errors.add(e.getMessage());
            }
        }
        return errors;
    }

    private static List<String> insertRows(List<SObject> rows) {
        List<String> errors = new List<String>();
        try {
            List<Database.SaveResult> results = Database.insertImmediate(rows);
            for (Database.SaveResult r : results) {
                errors.add(r.isSuccess() ? null : r.getErrors()[0].getMessage());
            }
        } catch (Exception e) {
            errors.clear();
            for (Integer i = 0; i < rows.size(); i++) {
                errors.add(e.getMessage());
            }
        }
        return errors;
    }
}
