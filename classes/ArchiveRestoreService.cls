/**
 * Turns archived JSON back into real records.
 *
 * - Idempotent: records are upserted on Legacy_Id__c (External Id holding the ORIGINAL Id),
 *   so re-running never creates duplicates.
 * - Skips records whose original still exists in the source object.
 * - Lookups that point to deleted/inactive records are cleared (and reported as warnings).
 * - Only createable fields are written (read-only / system fields are ignored).
 */
public with sharing class ArchiveRestoreService {
    public static final String LEGACY_FIELD = 'Legacy_Id__c';
    static final Integer MAX_MESSAGES = 25;
    static final Set<String> SKIP_TEXT_ID_FIELDS = new Set<String>{
        'legacy_id__c', 'name', 'subject', 'title'
    };

    public class Result {
        @AuraEnabled public Integer total = 0;
        @AuraEnabled public Integer restored = 0;             // dry run: would be created
        @AuraEnabled public Integer alreadyRestored = 0;
        @AuraEnabled public Integer originalStillExists = 0;
        @AuraEnabled public Integer warnings = 0;
        @AuraEnabled public Integer failed = 0;
        @AuraEnabled public List<String> messages = new List<String>();

        public void note(String m) {
            if (messages.size() < MAX_MESSAGES) {
                messages.add(m);
            }
        }

        public void add(Result o) {
            total += o.total;
            restored += o.restored;
            alreadyRestored += o.alreadyRestored;
            originalStillExists += o.originalStillExists;
            warnings += o.warnings;
            failed += o.failed;
            for (String m : o.messages) {
                note(m);
            }
        }
    }

    public static Result process(String objName, List<Archive_Record__b> rows, Boolean dryRun) {
        Result res = new Result();
        res.total = rows.size();
        if (rows.isEmpty()) {
            return res;
        }
        Schema.DescribeSObjectResult d = ArchiveService.describe(objName);
        String name = d.getName();
        if (!d.isCreateable()) {
            throw new ArchiveService.ArchiveException('You do not have create permission on ' + name);
        }
        Map<String, Schema.SObjectField> fmap = d.fields.getMap();
        Schema.SObjectField legacyF = fmap.get(LEGACY_FIELD.toLowerCase());
        if (legacyF == null) {
            throw new ArchiveService.ArchiveException(
                name + ' has no ' + LEGACY_FIELD + ' field (Text 18, External Id, Unique). Create it to enable restore.');
        }
        if (!legacyF.getDescribe().isCreateable() || !legacyF.getDescribe().isUpdateable()) {
            throw new ArchiveService.ArchiveException(
                'You do not have write permission on ' + name + '.' + LEGACY_FIELD + '.');
        }

        // 1. Parse JSON
        Map<String, Map<String, Object>> parsed = new Map<String, Map<String, Object>>();
        for (Archive_Record__b r : rows) {
            try {
                parsed.put(r.Record_Id__c, (Map<String, Object>) JSON.deserializeUntyped(r.Data__c));
            } catch (Exception e) {
                res.failed++;
                res.note(r.Record_Id__c + ': invalid JSON in archive');
            }
        }
        if (parsed.isEmpty()) {
            return res;
        }

        // 2. Originals that still exist / records already restored
        Set<Id> idSet = new Set<Id>();
        for (String k : parsed.keySet()) {
            Id i = toId(k);
            if (i != null) {
                idSet.add(i);
            }
        }
        List<String> idStrs = new List<String>(parsed.keySet());
        Set<String> origExist = new Set<String>();
        String actWhere = ArchiveService.activityNotDeletedClause(name, true);
        String actAllRows = ArchiveService.allRowsClause(name);
        for (SObject s : Database.query('SELECT Id FROM ' + name + ' WHERE Id IN :idSet' + actWhere + actAllRows)) {
            origExist.add(String.valueOf(s.Id));
        }
        Set<String> already = new Set<String>();
        for (SObject s : Database.query(
            'SELECT ' + LEGACY_FIELD + ' FROM ' + name + ' WHERE ' + LEGACY_FIELD + ' IN :idStrs' + actWhere + actAllRows)) {
            already.add((String) s.get(LEGACY_FIELD));
        }

        // 3. Verify lookup targets (and ID-holding text fields like NPSP Contact_Id_for_Role__c)
        //    still exist (and users are active); remap to restored Legacy_Id__c records when available.
        Map<String, Schema.DescribeFieldResult> dcache = new Map<String, Schema.DescribeFieldResult>();
        Map<String, Set<Id>> refsByType = new Map<String, Set<Id>>();
        for (String rid : parsed.keySet()) {
            if (origExist.contains(rid) || already.contains(rid)) {
                continue;
            }
            Map<String, Object> m = parsed.get(rid);
            for (String k : m.keySet()) {
                Schema.DescribeFieldResult fd = fieldDescribe(fmap, dcache, k);
                Object rawVal = m.get(k);
                if (fd == null || rawVal == null || !fd.isCreateable()) {
                    continue;
                }
                Boolean isRef = fd.getType() == Schema.DisplayType.REFERENCE;
                if (!isRef && !isIdTextField(fd, rawVal)) {
                    continue;
                }
                Id refId = toId(rawVal);
                if (refId != null) {
                    String tn = refTypeName(refId);
                    if (tn == null) {
                        continue;
                    }
                    if (!refsByType.containsKey(tn)) {
                        refsByType.put(tn, new Set<Id>());
                    }
                    refsByType.get(tn).add(refId);
                }
            }
        }
        Set<Id> validRefs = new Set<Id>();
        Map<Id, Id> remappedRefs = new Map<Id, Id>();
        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        for (String tn : refsByType.keySet()) {
            Set<Id> cand = refsByType.get(tn);
            try {
                String activeClause = (tn == 'User' || tn == 'RecordType') ? ' AND IsActive = true' : '';
                String q = 'SELECT Id FROM ' + tn + ' WHERE Id IN :cand' + activeClause;
                for (SObject s : Database.query(q)) {
                    validRefs.add(s.Id);
                }
                // Check if any missing target records were restored earlier under a new Id (via Legacy_Id__c).
                if (tn != 'User' && tn != 'RecordType') {
                    Set<String> missingStrs = new Set<String>();
                    for (Id cid : cand) {
                        if (!validRefs.contains(cid)) {
                            missingStrs.add(String.valueOf(cid));
                        }
                    }
                    if (!missingStrs.isEmpty() && gd.containsKey(tn)
                        && gd.get(tn).getDescribe().fields.getMap().containsKey(LEGACY_FIELD.toLowerCase())) {
                        for (SObject s : Database.query(
                            'SELECT Id, ' + LEGACY_FIELD + ' FROM ' + tn + ' WHERE ' + LEGACY_FIELD + ' IN :missingStrs'
                        )) {
                            Id oldId = toId(s.get(LEGACY_FIELD));
                            if (oldId != null) {
                                remappedRefs.put(oldId, s.Id);
                            }
                        }
                    }
                }
            } catch (Exception e) {
                validRefs.addAll(cand); // cannot verify this type: let the DML decide
            }
        }

        // 4. Build records
        List<SObject> toUpsert = new List<SObject>();
        for (String rid : parsed.keySet()) {
            if (origExist.contains(rid)) {
                res.originalStillExists++;
                continue;
            }
            if (already.contains(rid)) {
                res.alreadyRestored++;
                continue;
            }
            Map<String, Object> m = parsed.get(rid);
            SObject so = d.getSObjectType().newSObject();
            Boolean warned = false;
            Boolean missingRequired = false;
            Boolean isOliConflict = name.equalsIgnoreCase('OpportunityLineItem')
                && m.get('UnitPrice') != null && m.get('TotalPrice') != null;
            Boolean isPersonAcc = name.equalsIgnoreCase('Account') && m.get('IsPersonAccount') == true;
            try {
                for (String k : m.keySet()) {
                    Schema.DescribeFieldResult fd = fieldDescribe(fmap, dcache, k);
                    Object v = m.get(k);
                    if (fd == null || v == null || !fd.isCreateable() || k.equalsIgnoreCase(LEGACY_FIELD)) {
                        continue;
                    }
                    if ((isOliConflict && k.equalsIgnoreCase('TotalPrice'))
                        || (isPersonAcc && k.equalsIgnoreCase('Name'))) {
                        continue;
                    }
                    Boolean isRef = fd.getType() == Schema.DisplayType.REFERENCE;
                    Boolean isIdText = !isRef && isIdTextField(fd, v);
                    if (isRef || isIdText) {
                        Id refId = toId(v);
                        if (refId != null && validRefs.contains(refId)) {
                            // original target still exists
                        } else if (refId != null && remappedRefs.containsKey(refId)) {
                            Id mapped = remappedRefs.get(refId);
                            v = isRef ? (Object) mapped : (Object) String.valueOf(mapped);
                        } else if (isRef && !fd.isNillable() && !fd.isDefaultedOnCreate()) {
                            missingRequired = true;
                            res.failed++;
                            res.note(rid + ': required lookup ' + fd.getName() + ' missing (' + v + ' deleted or inactive)');
                            break;
                        } else {
                            warned = true;
                            res.note(rid + ': ' + fd.getName() + ' cleared (' + v + ' deleted or inactive)');
                            continue;
                        }
                    }
                    so.put(fd.getName(), convert(fd.getType(), v));
                }
                if (missingRequired) {
                    continue;
                }
                so.put(LEGACY_FIELD, rid);
                toUpsert.add(so);
                if (warned) {
                    res.warnings++;
                }
            } catch (Exception e) {
                res.failed++;
                res.note(rid + ': ' + e.getMessage());
            }
        }

        if (dryRun) {
            res.restored = toUpsert.size();
            return res;
        }
        // Records restored earlier are no longer "archived": remove them from the archive too.
        Set<String> done = new Set<String>(already);
        if (toUpsert.isEmpty()) {
            removeFromArchive(name, rows, done);
            return res;
        }

        // 5. Upsert on the External Id (idempotent)
        List<SObject> typed = (List<SObject>) Type.forName('List<' + name + '>').newInstance();
        typed.addAll(toUpsert);
        List<Database.UpsertResult> results = Database.upsert(typed, legacyF, false);
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) {
                res.restored++;
                done.add((String) typed[i].get(LEGACY_FIELD));
            } else {
                res.failed++;
                res.note(typed[i].get(LEGACY_FIELD) + ': ' + results[i].getErrors()[0].getMessage());
            }
        }
        removeFromArchive(name, rows, done);
        return res;
    }

    /** A restored record leaves the archive: queue removal of its record + link rows. */
    static void removeFromArchive(String name, List<Archive_Record__b> rows, Set<String> restoredIds) {
        if (restoredIds.isEmpty()) {
            return;
        }
        List<Archive_Record__b> gone = new List<Archive_Record__b>();
        for (Archive_Record__b r : rows) {
            if (restoredIds.contains(r.Record_Id__c)) {
                gone.add(r);
            }
        }
        ArchivePurgeJob.enqueueFor(name, gone);
    }

    static Schema.DescribeFieldResult fieldDescribe(
        Map<String, Schema.SObjectField> fmap, Map<String, Schema.DescribeFieldResult> cache, String key
    ) {
        String lk = key.toLowerCase();
        if (!cache.containsKey(lk)) {
            Schema.SObjectField f = fmap.get(lk);
            cache.put(lk, f == null ? null : f.getDescribe());
        }
        return cache.get(lk);
    }

    static Boolean isIdTextField(Schema.DescribeFieldResult fd, Object rawVal) {
        if (fd.getType() != Schema.DisplayType.STRING || rawVal == null) {
            return false;
        }
        String lowerName = fd.getName().toLowerCase();
        if (SKIP_TEXT_ID_FIELDS.contains(lowerName)) {
            return false;
        }
        String s = String.valueOf(rawVal);
        if (s.length() != 18 && !(s.length() == 15 && lowerName.contains('id'))) {
            return false;
        }
        Id parsedId = toId(s);
        if (parsedId == null) {
            return false;
        }
        try {
            return parsedId.getSObjectType() != null;
        } catch (Exception e) {
            return false;
        }
    }

    static String refTypeName(Id refId) {
        try {
            Schema.SObjectType t = refId.getSObjectType();
            return t == null ? null : t.getDescribe().getName();
        } catch (Exception e) {
            return null;
        }
    }

    static Id toId(Object v) {
        try {
            return Id.valueOf(String.valueOf(v));
        } catch (Exception e) {
            return null;
        }
    }

    @TestVisible
    static Object convert(Schema.DisplayType t, Object v) {
        String s = String.valueOf(v);
        if (t == Schema.DisplayType.DATE) {
            return Date.valueOf(s);
        }
        if (t == Schema.DisplayType.DATETIME) {
            return (Datetime) JSON.deserialize('"' + s + '"', Datetime.class);
        }
        if (t == Schema.DisplayType.TIME) {
            return Time.newInstance(Integer.valueOf(s.substring(0, 2)), Integer.valueOf(s.substring(3, 5)),
                Integer.valueOf(s.substring(6, 8)), 0);
        }
        if (t == Schema.DisplayType.BOOLEAN) {
            return (v instanceof Boolean) ? (Boolean) v : Boolean.valueOf(s);
        }
        if (t == Schema.DisplayType.INTEGER) {
            return Decimal.valueOf(s).intValue();
        }
        if (t == Schema.DisplayType.LONG) {
            return Decimal.valueOf(s).longValue();
        }
        if (t == Schema.DisplayType.DOUBLE || t == Schema.DisplayType.CURRENCY || t == Schema.DisplayType.PERCENT) {
            return Decimal.valueOf(s);
        }
        return s; // text, picklist, id, reference, email, phone, url, textarea ...
    }
}
