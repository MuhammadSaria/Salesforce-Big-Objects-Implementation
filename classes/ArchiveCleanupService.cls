/**
 * Removes archive rows whose records have been restored.
 *
 * A row is removed ONLY when a record with Legacy_Id__c = the row's original Id exists in Salesforce
 * AND that restored record is older than the cutoff (so a restore is never cleaned up right away).
 * Rows that were never restored are always kept, and so is the archive of a restored record that
 * was deleted again (the restored copy is gone, so the archive is the only copy).
 *
 * Big Object rule: no Big Object read may follow DML in the same transaction. This class does
 * regular SOQL and Big Object deletes only (no DML), and callers read the Big Object first.
 */
public with sharing class ArchiveCleanupService {
    static final Integer MAX_MESSAGES = 25;

    public class Result {
        @AuraEnabled public Integer total = 0;        // archive rows examined
        @AuraEnabled public Integer purged = 0;       // rows removed (dry run: would be removed)
        @AuraEnabled public Integer linksPurged = 0;  // parent-link rows removed
        @AuraEnabled public Integer notRestored = 0;  // kept: no restored copy exists
        @AuraEnabled public Integer tooRecent = 0;    // kept: restored copy is newer than the cutoff
        @AuraEnabled public Integer failed = 0;
        @AuraEnabled public List<String> messages = new List<String>();

        public void note(String m) {
            if (messages.size() < MAX_MESSAGES) {
                messages.add(m);
            }
        }

        public void add(Result o) {
            total += o.total;
            purged += o.purged;
            linksPurged += o.linksPurged;
            notRestored += o.notRestored;
            tooRecent += o.tooRecent;
            failed += o.failed;
            for (String m : o.messages) {
                note(m);
            }
        }
    }

    public static Result process(String objName, List<Archive_Record__b> rows, Datetime cutoff, Boolean dryRun) {
        Result res = new Result();
        res.total = rows.size();
        if (rows.isEmpty()) {
            return res;
        }
        Schema.DescribeSObjectResult d = ArchiveService.describe(objName);
        String name = d.getName();
        String legacy = ArchiveRestoreService.LEGACY_FIELD;
        if (!d.fields.getMap().containsKey(legacy.toLowerCase())) {
            throw new ArchiveService.ArchiveException(
                name + ' has no ' + legacy + ' field, so nothing can have been restored and there is nothing to clean up.');
        }

        // Which archived records have a restored copy, and when was that copy created?
        Set<String> idStrs = new Set<String>();
        for (Archive_Record__b r : rows) {
            idStrs.add(r.Record_Id__c);
        }
        Map<String, Datetime> restoredAt = new Map<String, Datetime>();
        for (SObject s : Database.query(
            'SELECT ' + legacy + ', CreatedDate FROM ' + name + ' WHERE ' + legacy + ' IN :idStrs')) {
            restoredAt.put((String) s.get(legacy), (Datetime) s.get('CreatedDate'));
        }

        List<Archive_Record__b> eligible = new List<Archive_Record__b>();
        for (Archive_Record__b r : rows) {
            Datetime at = restoredAt.get(r.Record_Id__c);
            if (at == null) {
                res.notRestored++;
            } else if (at >= cutoff) {
                res.tooRecent++;
            } else {
                eligible.add(r);
            }
        }

        if (dryRun) {
            res.purged = eligible.size();
            return res;
        }
        if (eligible.isEmpty()) {
            return res;
        }

        // Links first: if the record row then fails to delete, it stays restorable from the Viewer.
        List<Archive_Link__b> links = linkRows(name, eligible);
        List<String> linkErrs = ArchiveStore.instance.deleteLinks(links);
        for (String e : linkErrs) {
            if (e == null) {
                res.linksPurged++;
            } else {
                res.note('Link row not removed: ' + e);
            }
        }

        List<Archive_Record__b> keys = new List<Archive_Record__b>();
        for (Archive_Record__b r : eligible) {
            keys.add(new Archive_Record__b(
                Object_Name__c = name, Created_Date__c = r.Created_Date__c, Record_Id__c = r.Record_Id__c));
        }
        List<String> errs = ArchiveStore.instance.deleteRows(keys);
        for (Integer i = 0; i < errs.size(); i++) {
            if (errs[i] == null) {
                res.purged++;
            } else {
                res.failed++;
                res.note(keys[i].Record_Id__c + ': ' + errs[i]);
            }
        }
        return res;
    }

    /** Rebuilds the parent-link index keys from each archived record's JSON. */
    public static List<Archive_Link__b> linkRows(String name, List<Archive_Record__b> rows) {
        List<String> parentFields = ArchiveService.parentRefFields(name);
        List<Archive_Link__b> out = new List<Archive_Link__b>();
        for (Archive_Record__b r : rows) {
            Map<String, Object> m;
            try {
                m = (Map<String, Object>) JSON.deserializeUntyped(r.Data__c);
            } catch (Exception e) {
                continue; // unreadable JSON: it never produced link rows we could rebuild
            }
            Set<String> seen = new Set<String>();
            for (String f : parentFields) {
                Object v = m.get(f);
                if (v == null) {
                    continue;
                }
                String parentId = String.valueOf(v);
                if (parentId.length() < 15 || !seen.add(parentId)) {
                    continue;
                }
                out.add(new Archive_Link__b(
                    Parent_Id__c = parentId, Object_Name__c = name,
                    Created_Date__c = r.Created_Date__c, Record_Id__c = r.Record_Id__c));
            }
        }
        return out;
    }
}
