/**
 * Freezes a job's matching source-record IDs in the selection Big Object.
 * Also captures the earliest and latest CreatedDate of the matched cohort so
 * filter-only jobs (without a user-entered date range) get exact date bounds
 * for the Viewer, Restore, and Cleanup stages.
 */
public with sharing class ArchiveSelectionBatch implements Database.Batchable<SObject>, Database.Stateful {
    private Id jobId;
    private String objName;
    private Date fromD;
    private Date toD;
    private String filtersJson;
    private Integer selected = 0;
    private Integer failed = 0;
    private Datetime minCreated;
    private Datetime maxCreated;
    private String errorLog = '';

    public ArchiveSelectionBatch(Id jobId, String objName, Date fromD, Date toD, String filtersJson) {
        this.jobId = jobId;
        this.objName = objName;
        this.fromD = fromD;
        this.toD = toD;
        this.filtersJson = filtersJson;
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        String query = 'SELECT Id, CreatedDate FROM ' + ArchiveService.describe(objName).getName();
        return ArchiveService.getFilteredQueryLocator(objName, fromD, toD, filtersJson, query);
    }

    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        List<Archive_Selection__b> selections = new List<Archive_Selection__b>();
        List<String> ids = new List<String>();
        List<Datetime> createdDates = new List<Datetime>();
        for (SObject record : scope) {
            String recordId = String.valueOf(record.get('Id'));
            ids.add(recordId);
            createdDates.add((Datetime) record.get('CreatedDate'));
            selections.add(new Archive_Selection__b(
                Job_Id__c = String.valueOf(jobId),
                Record_Id__c = recordId
            ));
        }

        List<String> errors = ArchiveStore.instance.writeSelections(selections);
        for (Integer i = 0; i < errors.size(); i++) {
            if (errors[i] == null) {
                selected++;
                Datetime created = createdDates[i];
                if (created != null) {
                    if (minCreated == null || created < minCreated) {
                        minCreated = created;
                    }
                    if (maxCreated == null || created > maxCreated) {
                        maxCreated = created;
                    }
                }
            } else {
                failed++;
                errorLog = ArchiveService.appendLog(errorLog, ids[i] + ': selection manifest write failed: ' + errors[i]);
            }
        }
    }

    public void finish(Database.BatchableContext bc) {
        String batchErr = ArchiveService.batchFailureSummary(bc == null ? null : bc.getJobId());
        if (!String.isBlank(batchErr)) {
            failed++;
            errorLog = ArchiveService.appendLog(errorLog, batchErr);
        }
        Date effectiveFrom = fromD != null ? fromD : (minCreated != null ? minCreated.dateGmt() : null);
        Date effectiveTo = toD != null ? toD : (maxCreated != null ? maxCreated.dateGmt() : null);

        Map<String, Object> values = new Map<String, Object>{
            'Record_Count__c' => selected,
            'Estimated_MB__c' => ArchiveService.estimateMb(selected),
            'Failed_Count__c' => failed
        };
        if (effectiveFrom != null) {
            values.put('From_Date__c', effectiveFrom);
        }
        if (effectiveTo != null) {
            values.put('To_Date__c', effectiveTo);
        }

        if (failed > 0) {
            values.put('Status__c', 'Failed');
            errorLog = ArchiveService.appendLog(errorLog,
                failed + ' record(s) could not be added to the selection manifest; no later stage was started.');
        } else if (selected == 0) {
            values.put('Status__c', 'Failed');
            errorLog = ArchiveService.appendLog(errorLog, 'No records matched the selected filters and date range.');
        } else {
            values.put('Status__c', 'Backing Up');
        }
        if (!String.isBlank(errorLog)) {
            values.put('Error_Log__c', errorLog);
        }
        ArchiveService.updateJob(jobId, values);

        if (failed > 0 && !Test.isRunningTest()) {
            Database.executeBatch(new ArchiveSelectionCleanupBatch(jobId, null, 'Failed', ''), 200);
        } else if (failed == 0 && selected > 0 && !Test.isRunningTest()) {
            Database.executeBatch(new ArchiveBackupBatch(jobId, objName, effectiveFrom, effectiveTo), 100);
        }
    }
}
