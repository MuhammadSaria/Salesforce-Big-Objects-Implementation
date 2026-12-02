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

    /** Writes the frozen source-record IDs for an archive job. */
    public virtual List<String> writeSelections(List<Archive_Selection__b> rows) {
        return insertRows(rows);
    }

    /** Reads one index-ordered page of a job's manifest. */
    public virtual List<Archive_Selection__b> readSelections(String jobId, String afterRecordId, Integer maxRows) {
        if (String.isBlank(afterRecordId)) {
            return [
                SELECT Job_Id__c, Record_Id__c
                FROM Archive_Selection__b
                WHERE Job_Id__c = :jobId
                LIMIT :maxRows
            ];
        }
        return [
            SELECT Job_Id__c, Record_Id__c
            FROM Archive_Selection__b
            WHERE Job_Id__c = :jobId AND Record_Id__c > :afterRecordId
            LIMIT :maxRows
        ];
    }

    /** Removes manifest rows after the archive stage has completed. */
    public virtual List<String> deleteSelections(List<Archive_Selection__b> rows) {
        return removeRows(rows);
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

    /** Reads the next index-ordered archive rows after a Created Date / Record Id cursor. */
    public virtual List<Archive_Record__b> readAfter(
        String objName, Datetime afterDate, String afterRecordId, Datetime toDt, Integer maxRows
    ) {
        List<Archive_Record__b> rows = [
            SELECT Record_Id__c, Created_Date__c, Data__c, Job_Id__c
            FROM Archive_Record__b
            WHERE Object_Name__c = :objName
              AND Created_Date__c = :afterDate
              AND Record_Id__c > :afterRecordId
            LIMIT :maxRows
        ];
        Integer remaining = maxRows - rows.size();
        if (remaining > 0) {
            List<Archive_Record__b> laterRows = [
                SELECT Record_Id__c, Created_Date__c, Data__c, Job_Id__c
                FROM Archive_Record__b
                WHERE Object_Name__c = :objName
                  AND Created_Date__c > :afterDate
                  AND Created_Date__c <= :toDt
                LIMIT :remaining
            ];
            rows.addAll(laterRows);
        }
        return rows;
    }

    /** Reads one archived record by its complete Big Object index. */
    public virtual List<Archive_Record__b> readOne(String objName, Datetime createdDate, String recordId) {
        return [
            SELECT Record_Id__c, Created_Date__c, Data__c, Job_Id__c
            FROM Archive_Record__b
            WHERE Object_Name__c = :objName
              AND Created_Date__c = :createdDate
              AND Record_Id__c = :recordId
            LIMIT 1
        ];
    }

    /** Bulk-reads archived records matching any of the given Created_Date__c values (1 SOQL). */
    public virtual List<Archive_Record__b> readByCreatedDates(
        String objName, Set<Datetime> createdDates, Integer maxRows
    ) {
        if (createdDates == null || createdDates.isEmpty()) {
            return new List<Archive_Record__b>();
        }
        return [
            SELECT Record_Id__c, Created_Date__c, Data__c, Job_Id__c
            FROM Archive_Record__b
            WHERE Object_Name__c = :objName
              AND Created_Date__c IN :createdDates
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

    /** Reads the next index-ordered rows for one object after a pagination cursor. */
    public virtual List<Archive_Link__b> readLinksAfter(
        String parentId, String objName, Datetime afterDate, String afterRecordId,
        Datetime fromDt, Datetime toDt, Integer maxRows
    ) {
        if (afterDate == null) {
            return readLinks(parentId, objName, fromDt, toDt, maxRows);
        }

        List<Archive_Link__b> rows = [
            SELECT Object_Name__c, Created_Date__c, Record_Id__c, Summary__c, Job_Id__c
            FROM Archive_Link__b
            WHERE Parent_Id__c = :parentId AND Object_Name__c = :objName
              AND Created_Date__c = :afterDate AND Record_Id__c > :afterRecordId
            LIMIT :maxRows
        ];
        Integer remaining = maxRows - rows.size();
        if (remaining > 0) {
            List<Archive_Link__b> laterRows;
            if (toDt == null) {
                laterRows = [
                    SELECT Object_Name__c, Created_Date__c, Record_Id__c, Summary__c, Job_Id__c
                    FROM Archive_Link__b
                    WHERE Parent_Id__c = :parentId AND Object_Name__c = :objName
                      AND Created_Date__c > :afterDate
                    LIMIT :remaining
                ];
            } else {
                laterRows = [
                    SELECT Object_Name__c, Created_Date__c, Record_Id__c, Summary__c, Job_Id__c
                    FROM Archive_Link__b
                    WHERE Parent_Id__c = :parentId AND Object_Name__c = :objName
                      AND Created_Date__c > :afterDate AND Created_Date__c <= :toDt
                    LIMIT :remaining
                ];
            }
            rows.addAll(laterRows);
        }
        return rows;
    }

    /** Returns the next object name in the parent-first Big Object index. */
    public virtual String nextLinkObject(String parentId, String afterObject) {
        Archive_Link__b row;
        if (afterObject == null) {
            List<Archive_Link__b> firstRows = [
                SELECT Object_Name__c FROM Archive_Link__b
                WHERE Parent_Id__c = :parentId LIMIT 1
            ];
            row = firstRows.isEmpty() ? null : firstRows[0];
        } else {
            List<Archive_Link__b> nextRows = [
                SELECT Object_Name__c FROM Archive_Link__b
                WHERE Parent_Id__c = :parentId AND Object_Name__c > :afterObject LIMIT 1
            ];
            row = nextRows.isEmpty() ? null : nextRows[0];
        }
        return row == null ? null : row.Object_Name__c;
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
