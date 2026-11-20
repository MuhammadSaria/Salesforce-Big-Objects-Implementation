/**
 * Backs the "Archived Related Records" component on record pages:
 * finds archived (typically deleted) child records of the record being viewed and restores them.
 */
public with sharing class ArchiveRelatedController {
    static final Integer READ_LIMIT = 2000;
    static final Integer DISPLAY_LIMIT = 200;
    static final Integer MAX_SELECTED = 50;
    static final String LEGACY = ArchiveRestoreService.LEGACY_FIELD;

    public class RelatedRow {
        @AuraEnabled public String key;        // objectApiName|createdMillis|recordId
        @AuraEnabled public String recordId;
        @AuraEnabled public String objectName;
        @AuraEnabled public String objectLabel;
        @AuraEnabled public String summary;
        @AuraEnabled public Datetime createdDate;
        @AuraEnabled public String status;     // Archived | Restored | Exists
    }

    @AuraEnabled
    public static List<RelatedRow> searchRelated(
        Id parentId, String childObject, Date fromDate, Date toDate, String searchText
    ) {
        try {
            if (parentId == null) {
                throw new ArchiveService.ArchiveException('No parent record.');
            }
            if ((fromDate == null) != (toDate == null)) {
                throw new ArchiveService.ArchiveException('Please select both From and To dates, or neither.');
            }
            if (fromDate != null && fromDate > toDate) {
                throw new ArchiveService.ArchiveException('From date cannot be after To date.');
            }
            String apiName = String.isBlank(childObject) ? null : ArchiveService.describe(childObject).getName();
            Datetime fromDt = fromDate == null ? null : ArchiveService.startOf(fromDate);
            Datetime toDt = toDate == null ? null : ArchiveService.endExclusive(toDate).addSeconds(-1);

            // Big Object read FIRST (no Big Object access is allowed after DML).
            List<Archive_Link__b> links =
                ArchiveStore.instance.readLinks(String.valueOf(parentId), apiName, fromDt, toDt, READ_LIMIT);

            Set<String> allowed = ArchiveService.allowedObjects();
            String needle = String.isBlank(searchText) ? null : searchText.trim().toLowerCase();
            Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
            List<RelatedRow> rows = new List<RelatedRow>();
            Map<String, Set<String>> idsByObject = new Map<String, Set<String>>();

            for (Archive_Link__b l : links) {
                if (!allowed.contains(l.Object_Name__c.toLowerCase()) || gd.get(l.Object_Name__c) == null) {
                    continue;
                }
                if (apiName == null && fromDt != null && (l.Created_Date__c < fromDt || l.Created_Date__c > toDt)) {
                    continue; // date range is applied in memory when no object is chosen
                }
                if (needle != null && !(l.Summary__c != null && l.Summary__c.toLowerCase().contains(needle))) {
                    continue;
                }
                RelatedRow r = new RelatedRow();
                r.recordId = l.Record_Id__c;
                r.objectName = l.Object_Name__c;
                r.objectLabel = gd.get(l.Object_Name__c).getDescribe().getLabel();
                r.summary = l.Summary__c;
                r.createdDate = l.Created_Date__c;
                r.key = l.Object_Name__c + '|' + l.Created_Date__c.getTime() + '|' + l.Record_Id__c;
                r.status = 'Archived';
                rows.add(r);
                if (rows.size() >= DISPLAY_LIMIT) {
                    break;
                }
            }
            for (RelatedRow r : rows) {
                if (!idsByObject.containsKey(r.objectName)) {
                    idsByObject.put(r.objectName, new Set<String>());
                }
                idsByObject.get(r.objectName).add(r.recordId);
            }
            Map<String, String> statusById = statuses(idsByObject);
            // Only records that are really gone are listed. A record that exists in Salesforce
            // (still there, or already restored) is not "archived" any more, so it is not shown.
            // Rows left behind by an earlier restore are removed from the archive here.
            List<RelatedRow> shown = new List<RelatedRow>();
            List<Archive_Record__b> staleRecords = new List<Archive_Record__b>();
            List<Archive_Link__b> staleLinks = new List<Archive_Link__b>();
            for (RelatedRow r : rows) {
                String st = statusById.get(r.recordId);
                if (st == null) {
                    shown.add(r);
                } else if (st == 'Restored') {
                    staleRecords.add(new Archive_Record__b(
                        Object_Name__c = r.objectName, Created_Date__c = r.createdDate, Record_Id__c = r.recordId));
                    staleLinks.add(new Archive_Link__b(
                        Parent_Id__c = String.valueOf(parentId), Object_Name__c = r.objectName,
                        Created_Date__c = r.createdDate, Record_Id__c = r.recordId));
                }
            }
            try {
                ArchivePurgeJob.purge(staleRecords, staleLinks); // no DML in this transaction
            } catch (Exception e) {
                System.debug(LoggingLevel.WARN, 'Archive purge skipped: ' + e.getMessage());
            }
            return shown;
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static ArchiveRestoreService.Result dryRunRestore(List<String> keys) {
        try {
            return run(keys, true);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static ArchiveRestoreService.Result restoreRelated(List<String> keys) {
        try {
            return run(keys, false);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    // ---------- helpers ----------

    static ArchiveRestoreService.Result run(List<String> keys, Boolean dryRun) {
        if (keys == null || keys.isEmpty()) {
            throw new ArchiveService.ArchiveException('Select at least one record.');
        }
        if (keys.size() > MAX_SELECTED) {
            throw new ArchiveService.ArchiveException('Select at most ' + MAX_SELECTED + ' records at a time.');
        }
        ArchiveRestoreService.Result res = new ArchiveRestoreService.Result();
        Map<String, List<Archive_Record__b>> rowsByObject = new Map<String, List<Archive_Record__b>>();
        Map<String, Set<String>> readDone = new Map<String, Set<String>>(); // objectName -> "millis" already read

        // Phase 1: ALL Big Object reads (none are allowed after DML in this transaction).
        for (String key : new Set<String>(keys)) {
            List<String> p = key.split('\\|');
            if (p.size() != 3) {
                throw new ArchiveService.ArchiveException('Invalid selection.');
            }
            String apiName = ArchiveService.describe(p[0]).getName();
            Long ms = Long.valueOf(p[1]);
            if (!rowsByObject.containsKey(apiName)) {
                rowsByObject.put(apiName, new List<Archive_Record__b>());
                readDone.put(apiName, new Set<String>());
            }
            Boolean found = false;
            if (readDone.get(apiName).add(p[1])) {
                Datetime at = Datetime.newInstance(ms);
                for (Archive_Record__b b : ArchiveStore.instance.read(apiName, at, at, 200)) {
                    rowsByObject.get(apiName).add(b);
                }
            }
            for (Archive_Record__b b : rowsByObject.get(apiName)) {
                if (b.Record_Id__c == p[2]) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                res.total++;
                res.failed++;
                res.note(p[2] + ': not found in archive');
            }
        }

        // Phase 2: rebuild records. Only rows that were selected are restored.
        Set<String> wanted = new Set<String>();
        for (String key : keys) {
            wanted.add(key.split('\\|')[2]);
        }
        for (String apiName : rowsByObject.keySet()) {
            List<Archive_Record__b> chosen = new List<Archive_Record__b>();
            Set<String> added = new Set<String>();
            for (Archive_Record__b b : rowsByObject.get(apiName)) {
                if (wanted.contains(b.Record_Id__c) && added.add(b.Record_Id__c)) {
                    chosen.add(b);
                }
            }
            if (!chosen.isEmpty()) {
                res.add(ArchiveRestoreService.process(apiName, chosen, dryRun));
            }
        }
        return res;
    }

    /** Record Id -> 'Exists' (original still in Salesforce) or 'Restored' (already restored). */
    static Map<String, String> statuses(Map<String, Set<String>> idsByObject) {
        Map<String, String> out = new Map<String, String>();
        for (String obj : idsByObject.keySet()) {
            Set<String> idStrs = idsByObject.get(obj);
            Set<Id> idSet = new Set<Id>();
            for (String s : idStrs) {
                idSet.add(s);
            }
            for (SObject s : Database.query('SELECT Id FROM ' + obj + ' WHERE Id IN :idSet')) {
                out.put(String.valueOf(s.Id), 'Exists');
            }
            Map<String, Schema.SObjectField> fmap = Schema.getGlobalDescribe().get(obj).getDescribe().fields.getMap();
            if (fmap.containsKey(LEGACY.toLowerCase())) {
                for (SObject s : Database.query(
                    'SELECT ' + LEGACY + ' FROM ' + obj + ' WHERE ' + LEGACY + ' IN :idStrs')) {
                    out.put((String) s.get(LEGACY), 'Restored');
                }
            }
        }
        return out;
    }

    static AuraHandledException aura(Exception e) {
        AuraHandledException ex = new AuraHandledException(e.getMessage());
        ex.setMessage(e.getMessage());
        return ex;
    }
}
