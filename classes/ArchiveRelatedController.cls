/**
 * Backs the "Archived Related Records" component on record pages:
 * finds archived (typically deleted) child records of the record being viewed and restores them.
 */
public with sharing class ArchiveRelatedController {
    static final Integer DISPLAY_LIMIT = 5;
    static final Integer SCAN_LIMIT = 25;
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

    public class RelatedPage {
        @AuraEnabled public List<RelatedRow> rows;
        @AuraEnabled public String nextCursor;
        @AuraEnabled public Boolean hasMore;
    }

    public class RelatedObjectOption implements Comparable {
        @AuraEnabled public String label;
        @AuraEnabled public String value;

        public RelatedObjectOption(String label, String value) {
            this.label = label;
            this.value = value;
        }

        public Integer compareTo(Object other) {
            return label.compareTo(((RelatedObjectOption) other).label);
        }
    }

    @AuraEnabled
    public static List<RelatedObjectOption> getRelatedObjectOptions(Id parentId) {
        try {
            requireParentAccess(parentId, false);
            Set<String> allowed = ArchiveService.allowedObjects();
            Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
            List<RelatedObjectOption> options = new List<RelatedObjectOption>();
            String objectName = ArchiveStore.instance.nextLinkObject(String.valueOf(parentId), null);
            while (objectName != null) {
                Schema.SObjectType objectType = gd.get(objectName);
                if (allowed.contains(objectName.toLowerCase()) && objectType != null) {
                    String apiName = objectType.getDescribe().getName();
                    options.add(new RelatedObjectOption(
                        objectType.getDescribe().getLabel(), apiName));
                }
                objectName = ArchiveStore.instance.nextLinkObject(String.valueOf(parentId), objectName);
            }
            options.sort();
            return options;
        } catch (Exception e) {
            throw aura(e);
        }
    }

    @AuraEnabled
    public static RelatedPage searchRelated(
        Id parentId, String childObject, Date fromDate, Date toDate, String searchText, String cursor
    ) {
        try {
            requireParentAccess(parentId, false);
            if ((fromDate == null) != (toDate == null)) {
                throw new ArchiveService.ArchiveException('Please select both From and To dates, or neither.');
            }
            if (fromDate != null && fromDate > toDate) {
                throw new ArchiveService.ArchiveException('From date cannot be after To date.');
            }
            String apiName = String.isBlank(childObject) ? null : ArchiveService.describe(childObject).getName();
            Datetime fromDt = fromDate == null ? null : ArchiveService.startOf(fromDate);
            Datetime toDt = toDate == null ? null : ArchiveService.endInclusive(toDate);

            String afterObject;
            Datetime afterDate;
            String afterRecordId;
            if (!String.isBlank(cursor)) {
                List<String> cursorParts = cursor.split('\\|');
                if (cursorParts.size() != 3) {
                    throw new ArchiveService.ArchiveException('Invalid pagination cursor.');
                }
                afterObject = ArchiveService.describe(cursorParts[0]).getName();
                if (apiName != null && afterObject != apiName) {
                    throw new ArchiveService.ArchiveException('Pagination cursor does not match the selected object.');
                }
                afterDate = Datetime.newInstance(Long.valueOf(cursorParts[1]));
                afterRecordId = cursorParts[2];
                if (fromDt != null && (afterDate < fromDt || afterDate > toDt)) {
                    throw new ArchiveService.ArchiveException('Pagination cursor is outside the selected date range.');
                }
            }

            // Big Object reads happen before any purge DML.
            List<Archive_Link__b> links = new List<Archive_Link__b>();
            String currentObject = apiName == null
                ? (afterObject == null
                    ? ArchiveStore.instance.nextLinkObject(String.valueOf(parentId), null)
                    : afterObject)
                : apiName;
            Datetime currentAfterDate = afterDate;
            String currentAfterRecordId = afterRecordId;
            while (currentObject != null && links.size() <= SCAN_LIMIT) {
                Integer remaining = SCAN_LIMIT + 1 - links.size();
                List<Archive_Link__b> batch = ArchiveStore.instance.readLinksAfter(
                    String.valueOf(parentId), currentObject, currentAfterDate, currentAfterRecordId,
                    fromDt, toDt, remaining);
                links.addAll(batch);
                if (apiName != null || batch.size() == remaining) {
                    break;
                }
                currentObject = ArchiveStore.instance.nextLinkObject(String.valueOf(parentId), currentObject);
                currentAfterDate = null;
                currentAfterRecordId = null;
            }

            Set<String> allowed = ArchiveService.allowedObjects();
            String needle = String.isBlank(searchText) ? null : searchText.trim().toLowerCase();
            Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
            List<RelatedRow> candidates = new List<RelatedRow>();
            Map<String, Set<String>> idsByObject = new Map<String, Set<String>>();

            Boolean moreInIndex = links.size() > SCAN_LIMIT;
            Integer inspectCount = Math.min(links.size(), SCAN_LIMIT);
            for (Integer i = 0; i < inspectCount; i++) {
                Archive_Link__b l = links[i];
                if (!allowed.contains(l.Object_Name__c.toLowerCase()) || gd.get(l.Object_Name__c) == null) {
                    continue;
                }
                if (fromDt != null && (l.Created_Date__c < fromDt || l.Created_Date__c > toDt)) {
                    continue;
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
                candidates.add(r);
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
            Boolean foundOverflow = false;
            for (RelatedRow r : candidates) {
                String st = statusById.get(r.recordId);
                if (st == null) {
                    if (shown.size() < DISPLAY_LIMIT) {
                        shown.add(r);
                    } else {
                        foundOverflow = true;
                        break;
                    }
                } else if (st == 'Restored') {
                    staleRecords.add(new Archive_Record__b(
                        Object_Name__c = r.objectName, Created_Date__c = r.createdDate, Record_Id__c = r.recordId));
                    staleLinks.add(new Archive_Link__b(
                        Parent_Id__c = String.valueOf(parentId), Object_Name__c = r.objectName,
                        Created_Date__c = r.createdDate, Record_Id__c = r.recordId));
                }
            }
            for (RelatedRow r : shown) {
                if (!r.objectName.equalsIgnoreCase('Opportunity')
                    && !r.objectName.equalsIgnoreCase('npe03__Recurring_Donation__c')) {
                    continue;
                }
                List<Archive_Record__b> archivedRecords =
                    ArchiveStore.instance.readOne(r.objectName, r.createdDate, r.recordId);
                if (archivedRecords.isEmpty() || String.isBlank(archivedRecords[0].Data__c)) {
                    continue;
                }
                try {
                    Map<String, Object> archivedValues =
                        (Map<String, Object>) JSON.deserializeUntyped(archivedRecords[0].Data__c);
                    r.summary = ArchiveService.summaryOf(r.objectName, archivedValues);
                } catch (Exception e) {
                    System.debug(LoggingLevel.WARN,
                        'Archive summary could not be refreshed for ' + r.recordId + ': ' + e.getMessage());
                }
            }
            if (Schema.sObjectType.Archive_Record__b.isDeletable()
                && Schema.sObjectType.Archive_Link__b.isDeletable()) {
                try {
                    ArchivePurgeJob.purge(staleRecords, staleLinks); // no DML in this transaction
                } catch (Exception e) {
                    System.debug(LoggingLevel.WARN, 'Archive purge skipped: ' + e.getMessage());
                }
            }
            RelatedPage page = new RelatedPage();
            page.rows = shown;
            page.hasMore = foundOverflow || moreInIndex;
            if (page.hasMore) {
                if (foundOverflow) {
                    page.nextCursor = shown[DISPLAY_LIMIT - 1].key;
                } else if (inspectCount > 0) {
                    Archive_Link__b lastLink = links[inspectCount - 1];
                    page.nextCursor = lastLink.Object_Name__c + '|' + lastLink.Created_Date__c.getTime()
                        + '|' + lastLink.Record_Id__c;
                }
            }
            return page;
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

    @AuraEnabled
    public static ArchiveRestoreService.Result restoreRelatedForParent(Id parentId, List<String> keys) {
        try {
            requireParentAccess(parentId, true);
            return run(keys, false);
        } catch (Exception e) {
            throw aura(e);
        }
    }

    // ---------- helpers ----------

    static void requireParentAccess(Id parentId, Boolean requireEdit) {
        if (parentId == null) {
            throw new ArchiveService.ArchiveException('No parent record.');
        }
        List<UserRecordAccess> access = [
            SELECT RecordId, HasReadAccess, HasEditAccess
            FROM UserRecordAccess
            WHERE UserId = :UserInfo.getUserId() AND RecordId = :parentId
            LIMIT 1
        ];
        if (access.isEmpty() || !access[0].HasReadAccess) {
            throw new ArchiveService.ArchiveException('You do not have access to this parent record.');
        }
        if (requireEdit && !access[0].HasEditAccess) {
            throw new ArchiveService.ArchiveException('You do not have edit access on this parent record to restore children.');
        }
    }

    static ArchiveRestoreService.Result run(List<String> keys, Boolean dryRun) {
        if (keys == null || keys.isEmpty()) {
            throw new ArchiveService.ArchiveException('Select at least one record.');
        }
        if (keys.size() > MAX_SELECTED) {
            throw new ArchiveService.ArchiveException('Select at most ' + MAX_SELECTED + ' records at a time.');
        }
        ArchiveRestoreService.Result res = new ArchiveRestoreService.Result();
        Map<String, List<Archive_Record__b>> rowsByObject = new Map<String, List<Archive_Record__b>>();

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
            }
            Datetime at = Datetime.newInstance(ms);
            List<Archive_Record__b> found = ArchiveStore.instance.readOne(apiName, at, p[2]);
            if (found.isEmpty()) {
                res.total++;
                res.failed++;
                res.note(p[2] + ': not found in archive');
            } else {
                rowsByObject.get(apiName).add(found[0]);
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
