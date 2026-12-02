/**
 * Stage 1: backs up the frozen job manifest to CSV, then chains the archive batch.
 */
public with sharing class ArchiveBackupBatch implements Database.Batchable<SObject>, Database.Stateful {
    @TestVisible static Integer FLUSH_AT_CHARS = 750000;
    static final Integer MANIFEST_PAGE_SIZE = 5000;

    private Id jobId;
    private String objName;
    private Date fromD;
    private Date toD;
    private String afterRecordId;
    private Integer pageSize = 0;
    private String lastRecordId;

    private List<String> fields;
    private List<String> csvLines = new List<String>();
    private Integer csvChars = 0;
    private Integer part = 0;
    private Integer written = 0;
    private Integer failed = 0;
    private String errorLog = '';

    public ArchiveBackupBatch(Id jobId, String objName, Date fromD, Date toD) {
        this(jobId, objName, fromD, toD, null, 0, 0, 0, '');
    }

    ArchiveBackupBatch(
        Id jobId, String objName, Date fromD, Date toD, String afterRecordId,
        Integer written, Integer failed, Integer part, String errorLog
    ) {
        this.jobId = jobId;
        this.objName = objName;
        this.fromD = fromD;
        this.toD = toD;
        this.afterRecordId = afterRecordId;
        this.written = written;
        this.failed = failed;
        this.part = part;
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
            if (fields == null) {
                fields = ArchiveService.archiveFields(objName);
            }
            String query = ArchiveService.selectClause(objName) + ' WHERE Id IN :recordIds'
                + ArchiveService.activityNotDeletedClause(objName, true)
                + ArchiveService.allRowsClause(objName);
            Map<String, SObject> recordsById = new Map<String, SObject>();
            for (SObject record : Database.queryWithBinds(
                query, new Map<String, Object>{ 'recordIds' => recordIds }, AccessLevel.USER_MODE
            )) {
                recordsById.put(String.valueOf(record.get('Id')), record);
            }

            for (Archive_Selection__b selection : selections) {
                SObject record = recordsById.get(selection.Record_Id__c);
                if (record == null) {
                    failed++;
                    errorLog = ArchiveService.appendLog(errorLog,
                        selection.Record_Id__c + ': selected record is no longer available for backup');
                    continue;
                }
                if (csvLines.isEmpty()) {
                    String header = String.join(fields, ',');
                    csvLines.add(header);
                    csvChars += header.length() + 1;
                }
                List<String> cells = new List<String>();
                for (String fieldName : fields) {
                    cells.add(escape(record.get(fieldName)));
                }
                String line = String.join(cells, ',');
                csvLines.add(line);
                csvChars += line.length() + 1;
                written++;
                if (csvChars > FLUSH_AT_CHARS) {
                    flush();
                }
            }
        } catch (Exception e) {
            csvLines.clear();
            csvChars = 0;
            failed += selections.size();
            errorLog = ArchiveService.appendLog(errorLog, 'Backup error: ' + e.getMessage());
        }
    }

    public void finish(Database.BatchableContext bc) {
        try {
            flush();
        } catch (Exception e) {
            csvLines.clear();
            csvChars = 0;
            errorLog = ArchiveService.appendLog(errorLog, 'Backup flush error: ' + e.getMessage());
        }
        String batchErr = ArchiveService.batchFailureSummary(bc == null ? null : bc.getJobId());
        if (!String.isBlank(batchErr)) {
            failed++;
            errorLog = ArchiveService.appendLog(errorLog, batchErr);
        }

        if (String.isBlank(errorLog) && failed == 0 && pageSize == MANIFEST_PAGE_SIZE
            && !Test.isRunningTest()) {
            if (!String.isBlank(lastRecordId) && lastRecordId != afterRecordId) {
                Database.executeBatch(new ArchiveBackupBatch(
                    jobId, objName, fromD, toD, lastRecordId, written, failed, part, errorLog
                ), 100);
                return;
            }
            failed++;
            errorLog = ArchiveService.appendLog(
                errorLog, 'Backup batch cursor did not advance; aborting to prevent infinite loop.'
            );
        }

        if (written == 0 || failed > 0 || !String.isBlank(errorLog)) {
            if (String.isBlank(errorLog)) {
                errorLog = 'Backup did not include every record in the selected cohort.';
            }
            ArchiveService.updateJob(jobId, new Map<String, Object>{
                'Backed_Up_Count__c' => written,
                'Status__c' => 'Failed',
                'Error_Log__c' => ArchiveService.mergedJobLog(jobId, errorLog)
            });
            if (!Test.isRunningTest()) {
                Database.executeBatch(new ArchiveSelectionCleanupBatch(jobId, null, 'Failed', ''), 200);
            }
            return;
        }

        ArchiveService.updateJob(jobId, new Map<String, Object>{
            'Backed_Up_Count__c' => written,
            'Status__c' => 'Backed Up'
        });
        if (!Test.isRunningTest()) {
            ArchiveService.updateJob(jobId, new Map<String, Object>{ 'Status__c' => 'Archiving' });
            Database.executeBatch(new ArchiveBatch(jobId, objName, fromD, toD), 100);
        }
    }

    private void flush() {
        if (csvLines.isEmpty()) {
            return;
        }
        part++;
        String body = String.join(csvLines, '\n') + '\n';
        ContentVersion cv = new ContentVersion(
            Title = objName + '_backup_' + jobId + '_part' + part,
            PathOnClient = objName + '_backup_part' + part + '.csv',
            VersionData = Blob.valueOf(body),
            FirstPublishLocationId = jobId
        );
        insert cv;
        csvLines.clear();
        csvChars = 0;
    }

    private static String escape(Object value) {
        if (value == null) {
            return '';
        }
        String text = String.valueOf(value);
        if (text.contains(',') || text.contains('"') || text.contains('\n') || text.contains('\r')) {
            text = '"' + text.replace('"', '""') + '"';
        }
        return text;
    }
}
