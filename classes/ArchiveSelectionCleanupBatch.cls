/**
 * Removes temporary selection rows after archiving. Archive rows are the durable job record.
 */
public with sharing class ArchiveSelectionCleanupBatch implements Database.Batchable<SObject>, Database.Stateful {
    static final Integer MANIFEST_PAGE_SIZE = 5000;

    private Id jobId;
    private String afterRecordId;
    private String finalStatus;
    private Integer pageSize = 0;
    private String lastRecordId;
    private String errorLog;

    public ArchiveSelectionCleanupBatch(Id jobId, String afterRecordId, String finalStatus, String errorLog) {
        this.jobId = jobId;
        this.afterRecordId = afterRecordId;
        this.finalStatus = finalStatus;
        this.errorLog = errorLog;
    }

    public Iterable<SObject> start(Database.BatchableContext bc) {
        List<SObject> page = new List<SObject>();
        for (Archive_Selection__b selection :
            ArchiveStore.instance.readSelections(String.valueOf(jobId), afterRecordId, MANIFEST_PAGE_SIZE)) {
            page.add(selection);
        }
        pageSize = page.size();
        return page;
    }

    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        List<Archive_Selection__b> selections = new List<Archive_Selection__b>();
        for (SObject item : scope) {
            Archive_Selection__b selection = (Archive_Selection__b) item;
            selections.add(selection);
            if (lastRecordId == null || selection.Record_Id__c.compareTo(lastRecordId) > 0) {
                lastRecordId = selection.Record_Id__c;
            }
        }
        for (String error : ArchiveStore.instance.deleteSelections(selections)) {
            if (error != null) {
                errorLog = ArchiveService.appendLog(errorLog, 'Manifest cleanup failed: ' + error);
            }
        }
    }

    public void finish(Database.BatchableContext bc) {
        String batchErr = ArchiveService.batchFailureSummary(bc == null ? null : bc.getJobId());
        if (!String.isBlank(batchErr)) {
            errorLog = ArchiveService.appendLog(errorLog, batchErr);
        }
        if (pageSize == MANIFEST_PAGE_SIZE && !Test.isRunningTest()) {
            if (!String.isBlank(lastRecordId) && lastRecordId != afterRecordId) {
                Database.executeBatch(new ArchiveSelectionCleanupBatch(
                    jobId, lastRecordId, finalStatus, errorLog
                ), 200);
                return;
            }
            errorLog = ArchiveService.appendLog(
                errorLog, 'Selection cleanup cursor did not advance; aborting to prevent infinite loop.'
            );
        }
        Archive_Job__c job = [SELECT Error_Log__c FROM Archive_Job__c WHERE Id = :jobId];
        String log = job.Error_Log__c;
        if (!String.isBlank(errorLog)) {
            log = ArchiveService.appendLog(log, errorLog);
        }
        Map<String, Object> updates = new Map<String, Object>{ 'Error_Log__c' => log };
        if (!String.isBlank(finalStatus)) {
            updates.put('Status__c', finalStatus);
        }
        ArchiveService.updateJob(jobId, updates);
    }
}
