/**
 * Stage 3 (admin-approved): deletes ONLY the source records that are verified
 * to exist in the Big Object for this job, then empties them from the Recycle Bin
 * so storage is released immediately.
 *
 * New jobs run from their frozen Archive_Selection__b manifest (2 SOQL queries per
 * execute: 1 source query + 1 bulk Big Object check) and clean up the manifest on finish.
 * Legacy jobs created before Archive_Selection__b fall back to cursor-paging
 * Archive_Record__b directly for this job.
 */
public with sharing class ArchiveDeleteBatch implements Database.Batchable<SObject>, Database.Stateful {
    static final Integer MANIFEST_PAGE_SIZE = 5000;
    static final Integer ARCHIVE_PAGE_SIZE = 2000;
    static final Integer BULK_VERIFY_LIMIT = 2000;

    private Id jobId;
    private String objName;
    private Date fromD;
    private Date toD;

    private Boolean useManifest;
    private String afterRecordId;
    private Datetime afterCreatedDate;
    private Integer rawPageSize = 0;
    private String lastRecordId;
    private Datetime lastCreatedDate;

    private Integer deleted = 0;
    private Integer notDeleted = 0;
    private String errorLog = '';

    public ArchiveDeleteBatch(Id jobId, String objName, Date fromD, Date toD) {
        this(jobId, objName, fromD, toD, null, null, null, 0, 0, '');
    }

    ArchiveDeleteBatch(
        Id jobId, String objName, Date fromD, Date toD,
        Boolean useManifest, String afterRecordId, Datetime afterCreatedDate,
        Integer deleted, Integer notDeleted, String errorLog
    ) {
        this.jobId = jobId;
        this.objName = objName;
        this.fromD = fromD;
        this.toD = toD;
        this.useManifest = useManifest;
        this.afterRecordId = afterRecordId;
        this.afterCreatedDate = afterCreatedDate;
        this.deleted = deleted;
        this.notDeleted = notDeleted;
        this.errorLog = errorLog;
    }

    public Iterable<SObject> start(Database.BatchableContext bc) {
        List<SObject> page = new List<SObject>();
        if (useManifest == null || useManifest == true) {
            List<Archive_Selection__b> selections = ArchiveStore.instance.readSelections(
                String.valueOf(jobId), afterRecordId, MANIFEST_PAGE_SIZE
            );
            if (!selections.isEmpty() || useManifest == true) {
                useManifest = true;
                rawPageSize = selections.size();
                for (Archive_Selection__b s : selections) {
                    page.add(s);
                }
                return page;
            }
            // No manifest rows on first page => legacy pre-manifest job fallback.
            useManifest = false;
        }

        if (fromD == null || toD == null) {
            rawPageSize = 0;
            return page;
        }
        String apiName = ArchiveService.describe(objName).getName();
        Datetime fromDt = ArchiveService.startOf(fromD);
        Datetime toDt = ArchiveService.endInclusive(toD);
        List<Archive_Record__b> raw = afterCreatedDate == null
            ? ArchiveStore.instance.read(apiName, fromDt, toDt, ARCHIVE_PAGE_SIZE)
            : ArchiveStore.instance.readAfter(apiName, afterCreatedDate, afterRecordId, toDt, ARCHIVE_PAGE_SIZE);
        rawPageSize = raw.size();
        if (!raw.isEmpty()) {
            Archive_Record__b tail = raw[raw.size() - 1];
            lastCreatedDate = tail.Created_Date__c;
            lastRecordId = tail.Record_Id__c;
        }
        String jobStr = String.valueOf(jobId);
        for (Archive_Record__b row : raw) {
            if (row.Job_Id__c == jobStr) {
                page.add(row);
            }
        }
        return page;
    }

    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        if (scope.isEmpty()) {
            return;
        }
        String apiName = ArchiveService.describe(objName).getName();
        List<Id> toDelete = useManifest
            ? verifiedIdsFromManifest(apiName, scope)
            : existingIdsFromArchiveRows(apiName, scope);

        if (toDelete.isEmpty()) {
            return;
        }

        List<Id> purge = new List<Id>();
        Database.DeleteResult[] results = Database.delete(toDelete, false);
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) {
                deleted++;
                purge.add(toDelete[i]);
            } else {
                notDeleted++;
                errorLog = ArchiveService.appendLog(errorLog,
                    toDelete[i] + ': ' + results[i].getErrors()[0].getMessage());
            }
        }
        if (!purge.isEmpty()) {
            try {
                Database.emptyRecycleBin(purge);
            } catch (Exception e) {
                errorLog = ArchiveService.appendLog(errorLog, 'Recycle Bin purge warning: ' + e.getMessage());
            }
        }
    }

    private List<Id> verifiedIdsFromManifest(String apiName, List<SObject> scope) {
        List<String> selectedIds = new List<String>();
        Set<Id> idSet = new Set<Id>();
        for (SObject item : scope) {
            Archive_Selection__b sel = (Archive_Selection__b) item;
            String recId = sel.Record_Id__c;
            if (lastRecordId == null || recId.compareTo(lastRecordId) > 0) {
                lastRecordId = recId;
            }
            selectedIds.add(recId);
            idSet.add((Id) recId);
        }

        // 1. Source query (1 SOQL)
        Map<String, SObject> sourceById = new Map<String, SObject>();
        Set<Datetime> createdDates = new Set<Datetime>();
        String srcQuery = 'SELECT Id, CreatedDate FROM ' + apiName + ' WHERE Id IN :idSet'
            + ArchiveService.activityNotDeletedClause(apiName, true)
            + ArchiveService.allRowsClause(apiName);
        for (SObject r : Database.query(srcQuery)) {
            sourceById.put(String.valueOf(r.Id), r);
            Datetime cd = (Datetime) r.get('CreatedDate');
            if (cd != null) {
                createdDates.add(cd);
            }
        }
        if (sourceById.isEmpty()) {
            return new List<Id>();
        }

        // 2. Bulk Big Object verification (1 SOQL, before any DML)
        List<Archive_Record__b> bulkRows = ArchiveStore.instance.readByCreatedDates(
            apiName, createdDates, BULK_VERIFY_LIMIT
        );
        Boolean bulkCapped = bulkRows.size() >= BULK_VERIFY_LIMIT;
        String jobStr = String.valueOf(jobId);
        Set<String> verifiedIds = new Set<String>();
        for (Archive_Record__b row : bulkRows) {
            if (row.Job_Id__c == jobStr) {
                verifiedIds.add(row.Record_Id__c);
            }
        }

        List<Id> toDelete = new List<Id>();
        for (String recId : selectedIds) {
            SObject src = sourceById.get(recId);
            if (src == null) {
                continue; // already deleted earlier
            }
            if (verifiedIds.contains(recId)) {
                toDelete.add(src.Id);
                continue;
            }
            // Rare fallback only if a timestamp had >= 2000 archive rows.
            if (bulkCapped) {
                List<Archive_Record__b> exact = ArchiveStore.instance.readOne(
                    apiName, (Datetime) src.get('CreatedDate'), recId
                );
                if (!exact.isEmpty() && exact[0].Job_Id__c == jobStr) {
                    toDelete.add(src.Id);
                    continue;
                }
            }
            notDeleted++;
            errorLog = ArchiveService.appendLog(errorLog, recId + ': not found in archive, NOT deleted');
        }
        return toDelete;
    }

    private List<Id> existingIdsFromArchiveRows(String apiName, List<SObject> scope) {
        Set<Id> idSet = new Set<Id>();
        for (SObject item : scope) {
            Archive_Record__b row = (Archive_Record__b) item;
            idSet.add((Id) row.Record_Id__c);
        }
        List<Id> toDelete = new List<Id>();
        String srcQuery = 'SELECT Id FROM ' + apiName + ' WHERE Id IN :idSet'
            + ArchiveService.activityNotDeletedClause(apiName, true)
            + ArchiveService.allRowsClause(apiName);
        for (SObject r : Database.query(srcQuery)) {
            toDelete.add(r.Id);
        }
        return toDelete;
    }

    public void finish(Database.BatchableContext bc) {
        String batchErr = ArchiveService.batchFailureSummary(bc == null ? null : bc.getJobId());
        if (!String.isBlank(batchErr)) {
            notDeleted++;
            errorLog = ArchiveService.appendLog(errorLog, batchErr);
        }
        Integer pageLimit = useManifest == true ? MANIFEST_PAGE_SIZE : ARCHIVE_PAGE_SIZE;
        if (rawPageSize == pageLimit && !Test.isRunningTest()) {
            Boolean canAdvance = useManifest == true
                ? (!String.isBlank(lastRecordId) && lastRecordId != afterRecordId)
                : (lastCreatedDate != null && (lastCreatedDate != afterCreatedDate || lastRecordId != afterRecordId));
            if (canAdvance) {
                Database.executeBatch(new ArchiveDeleteBatch(
                    jobId, objName, fromD, toD,
                    useManifest, lastRecordId, lastCreatedDate,
                    deleted, notDeleted, errorLog
                ), 50);
                return;
            }
            notDeleted++;
            errorLog = ArchiveService.appendLog(
                errorLog, 'Delete batch cursor did not advance; aborting to prevent infinite loop.'
            );
        }

        String mergedLog = ArchiveService.mergedJobLog(jobId, errorLog);
        Boolean allFailed = (deleted == 0 && notDeleted > 0);
        if (allFailed) {
            Map<String, Object> failVals = new Map<String, Object>{
                'Deleted_Count__c' => deleted,
                'Failed_Count__c' => notDeleted,
                'Status__c' => 'Archived'
            };
            if (!String.isBlank(mergedLog)) {
                failVals.put('Error_Log__c', mergedLog);
            }
            ArchiveService.updateJob(jobId, failVals);
            return;
        }

        if (useManifest == true && !Test.isRunningTest()) {
            Map<String, Object> midVals = new Map<String, Object>{
                'Deleted_Count__c' => deleted,
                'Failed_Count__c' => notDeleted,
                'Status__c' => 'Cleaning Manifest'
            };
            if (!String.isBlank(mergedLog)) {
                midVals.put('Error_Log__c', mergedLog);
            }
            ArchiveService.updateJob(jobId, midVals);
            Database.executeBatch(new ArchiveSelectionCleanupBatch(jobId, null, 'Deleted', ''), 200);
            return;
        }

        Map<String, Object> vals = new Map<String, Object>{
            'Deleted_Count__c' => deleted,
            'Failed_Count__c' => notDeleted,
            'Status__c' => 'Deleted'
        };
        if (!String.isBlank(mergedLog)) {
            vals.put('Error_Log__c', mergedLog);
        }
        ArchiveService.updateJob(jobId, vals);
    }
}
