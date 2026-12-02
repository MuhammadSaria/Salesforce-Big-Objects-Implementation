/**
 * Stage 2: archives only the records in the job's frozen selection manifest.
 * Source records that fail are left in Salesforce; deletion remains a separate approved step.
 */
public with sharing class ArchiveBatch implements Database.Batchable<SObject>, Database.Stateful {
    static final Integer MANIFEST_PAGE_SIZE = 5000;

    private Id jobId;
    private String objName;
    private Date fromD;
    private Date toD;
    private String afterRecordId;
    private Integer pageSize = 0;
    private String lastRecordId;

    private Integer archived = 0;
    private Integer failed = 0;
    private Integer linkFailed = 0;
    private String firstLinkError = '';
    private String errorLog = '';

    public ArchiveBatch(Id jobId, String objName, Date fromD, Date toD) {
        this(jobId, objName, fromD, toD, null, 0, 0, 0, '');
    }

    ArchiveBatch(
        Id jobId, String objName, Date fromD, Date toD, String afterRecordId,
        Integer archived, Integer failed, Integer linkFailed, String errorLog
    ) {
        this.jobId = jobId;
        this.objName = objName;
        this.fromD = fromD;
        this.toD = toD;
        this.afterRecordId = afterRecordId;
        this.archived = archived;
        this.failed = failed;
        this.linkFailed = linkFailed;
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
        Set<Id> recordIds = new Set<Id>();
        for (SObject item : scope) {
            Archive_Selection__b selection = (Archive_Selection__b) item;
            selections.add(selection);
            String selectedId = selection.Record_Id__c;
            if (lastRecordId == null || selectedId.compareTo(lastRecordId) > 0) {
                lastRecordId = selectedId;
            }
            recordIds.add((Id) selectedId);
        }

        try {
            String query = ArchiveService.selectClause(objName) + ' WHERE Id IN :recordIds'
                + ArchiveService.activityNotDeletedClause(objName, true)
                + ArchiveService.allRowsClause(objName);
            Map<String, SObject> recordsById = new Map<String, SObject>();
            for (SObject record : Database.queryWithBinds(
                query, new Map<String, Object>{ 'recordIds' => recordIds }, AccessLevel.USER_MODE
            )) {
                recordsById.put(String.valueOf(record.get('Id')), record);
            }

            String apiName = ArchiveService.describe(objName).getName();
            Integer maxJson = ArchiveService.maxJsonLength();
            List<String> parentFields = ArchiveService.parentRefFields(objName);
            List<Archive_Record__b> rows = new List<Archive_Record__b>();
            List<String> rowIds = new List<String>();
            Map<String, List<Archive_Link__b>> linksById = new Map<String, List<Archive_Link__b>>();

            for (Archive_Selection__b selection : selections) {
                SObject record = recordsById.get(selection.Record_Id__c);
                if (record == null) {
                    failed++;
                    errorLog = ArchiveService.appendLog(errorLog,
                        selection.Record_Id__c + ': selected record is no longer available for archiving');
                    continue;
                }
                Map<String, Object> populated = record.getPopulatedFieldsAsMap();
                String json = JSON.serialize(populated);
                if (json.length() > maxJson) {
                    failed++;
                    errorLog = ArchiveService.appendLog(errorLog,
                        selection.Record_Id__c + ': JSON exceeds ' + maxJson + ' chars, not archived');
                    continue;
                }
                Datetime created = (Datetime) record.get('CreatedDate');
                rows.add(new Archive_Record__b(
                    Object_Name__c = apiName,
                    Created_Date__c = created,
                    Record_Id__c = selection.Record_Id__c,
                    Data__c = json,
                    Job_Id__c = String.valueOf(jobId),
                    Archived_On__c = System.now()
                ));
                rowIds.add(selection.Record_Id__c);
                linksById.put(selection.Record_Id__c,
                    buildLinks(populated, parentFields, apiName, created, selection.Record_Id__c));
            }

            if (rows.isEmpty()) {
                return;
            }
            List<String> errors = ArchiveStore.instance.write(rows);
            List<Archive_Link__b> links = new List<Archive_Link__b>();
            for (Integer i = 0; i < rows.size(); i++) {
                if (errors[i] == null) {
                    archived++;
                    links.addAll(linksById.get(rowIds[i]));
                } else {
                    failed++;
                    errorLog = ArchiveService.appendLog(errorLog, rowIds[i] + ': ' + errors[i]);
                }
            }
            if (!links.isEmpty()) {
                for (String error : ArchiveStore.instance.writeLinks(links)) {
                    if (error != null) {
                        linkFailed++;
                        if (String.isBlank(firstLinkError)) {
                            firstLinkError = error;
                        }
                    }
                }
            }
        } catch (Exception e) {
            failed += selections.size();
            errorLog = ArchiveService.appendLog(errorLog, 'Archive error: ' + e.getMessage());
        }
    }

    private List<Archive_Link__b> buildLinks(
        Map<String, Object> populated, List<String> parentFields, String apiName, Datetime created, String recId
    ) {
        List<Archive_Link__b> out = new List<Archive_Link__b>();
        Set<String> seen = new Set<String>();
        String summary = ArchiveService.summaryOf(apiName, populated);
        for (String fieldName : parentFields) {
            Object value = populated.get(fieldName);
            if (value == null) {
                continue;
            }
            String parentId = String.valueOf(value);
            if (parentId.length() < 15 || !seen.add(parentId)) {
                continue;
            }
            out.add(new Archive_Link__b(
                Parent_Id__c = parentId,
                Object_Name__c = apiName,
                Created_Date__c = created,
                Record_Id__c = recId,
                Summary__c = summary,
                Job_Id__c = String.valueOf(jobId)
            ));
        }
        return out;
    }

    public void finish(Database.BatchableContext bc) {
        String batchErr = ArchiveService.batchFailureSummary(bc == null ? null : bc.getJobId());
        if (!String.isBlank(batchErr)) {
            failed++;
            errorLog = ArchiveService.appendLog(errorLog, batchErr);
        }
        if (pageSize == MANIFEST_PAGE_SIZE && !Test.isRunningTest()) {
            if (!String.isBlank(lastRecordId) && lastRecordId != afterRecordId) {
                Database.executeBatch(new ArchiveBatch(
                    jobId, objName, fromD, toD, lastRecordId, archived, failed, linkFailed, errorLog
                ), 100);
                return;
            }
            failed++;
            errorLog = ArchiveService.appendLog(
                errorLog, 'Archive batch cursor did not advance; aborting to prevent infinite loop.'
            );
        }

        if (linkFailed > 0) {
            errorLog = ArchiveService.appendLog(errorLog, 'LINK: ' + linkFailed
                + ' parent-link row(s) could not be written'
                + (String.isBlank(firstLinkError) ? '' : ' (' + firstLinkError + ')')
                + '. Those records ARE archived but will not show on their parent record page; use the Viewer to find them.');
        }
        String finalStatus = archived > 0 || failed == 0 ? 'Archived' : 'Failed';
        String mergedLog = ArchiveService.mergedJobLog(jobId, errorLog);
        if (finalStatus == 'Archived' || Test.isRunningTest()) {
            // Keep the selection manifest alive for Archived jobs so Stage 3 Delete
            // processes only this job's cohort; Delete (or Restore) cleans it up afterwards.
            Map<String, Object> doneValues = new Map<String, Object>{
                'Archived_Count__c' => archived,
                'Failed_Count__c' => failed,
                'Status__c' => finalStatus
            };
            if (!String.isBlank(mergedLog)) {
                doneValues.put('Error_Log__c', mergedLog);
            }
            ArchiveService.updateJob(jobId, doneValues);
            return;
        }

        Map<String, Object> values = new Map<String, Object>{
            'Archived_Count__c' => archived,
            'Failed_Count__c' => failed,
            'Status__c' => 'Cleaning Manifest'
        };
        if (!String.isBlank(mergedLog)) {
            values.put('Error_Log__c', mergedLog);
        }
        ArchiveService.updateJob(jobId, values);
        Database.executeBatch(new ArchiveSelectionCleanupBatch(jobId, null, finalStatus, ''), 200);
    }
}
