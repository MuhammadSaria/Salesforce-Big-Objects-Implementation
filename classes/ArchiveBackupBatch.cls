/**
 * Stage 1: writes the records of the job to CSV Files (linked to the Archive Job),
 * then chains the archive batch.
 */
public with sharing class ArchiveBackupBatch implements Database.Batchable<SObject>, Database.Stateful {
    static final Integer FLUSH_AT_CHARS = 1500000;

    private Id jobId;
    private String objName;
    private Date fromD;
    private Date toD;

    private List<String> fields;
    private String csv = '';
    private Integer part = 0;
    private Integer written = 0;
    private String errorLog = '';

    public ArchiveBackupBatch(Id jobId, String objName, Date fromD, Date toD) {
        this.jobId = jobId;
        this.objName = objName;
        this.fromD = fromD;
        this.toD = toD;
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        Datetime fromDt = ArchiveService.startOf(fromD);
        Datetime toDtExcl = ArchiveService.endExclusive(toD);
        String q = ArchiveService.selectClause(objName)
            + ' WHERE CreatedDate >= :fromDt AND CreatedDate < :toDtExcl ORDER BY CreatedDate, Id';
        return Database.getQueryLocator(q);
    }

    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        try {
            if (fields == null) {
                fields = ArchiveService.archiveFields(objName);
            }
            for (SObject r : scope) {
                if (csv == '') {
                    csv = String.join(fields, ',') + '\n';
                }
                List<String> cells = new List<String>();
                for (String f : fields) {
                    cells.add(escape(r.get(f)));
                }
                csv += String.join(cells, ',') + '\n';
                written++;
            }
            if (csv.length() > FLUSH_AT_CHARS) {
                flush();
            }
        } catch (Exception e) {
            errorLog = ArchiveService.appendLog(errorLog, 'Backup error: ' + e.getMessage());
        }
    }

    public void finish(Database.BatchableContext bc) {
        try {
            flush();
        } catch (Exception e) {
            errorLog = ArchiveService.appendLog(errorLog, 'Backup flush error: ' + e.getMessage());
        }
        Boolean ok = String.isBlank(errorLog);
        Map<String, Object> vals = new Map<String, Object>{
            'Backed_Up_Count__c' => written,
            'Status__c' => ok ? 'Backed Up' : 'Failed'
        };
        if (!ok) {
            vals.put('Error_Log__c', errorLog);
        }
        ArchiveService.updateJob(jobId, vals);

        // Never continue to archive/delete when the backup did not complete.
        if (ok && !Test.isRunningTest()) {
            ArchiveService.updateJob(jobId, new Map<String, Object>{ 'Status__c' => 'Archiving' });
            Database.executeBatch(new ArchiveBatch(jobId, objName, fromD, toD), 100);
        }
    }

    private void flush() {
        if (String.isBlank(csv)) {
            return;
        }
        part++;
        ContentVersion cv = new ContentVersion(
            Title = objName + '_backup_' + jobId + '_part' + part,
            PathOnClient = objName + '_backup_part' + part + '.csv',
            VersionData = Blob.valueOf(csv),
            FirstPublishLocationId = jobId
        );
        insert cv;
        csv = '';
    }

    private static String escape(Object v) {
        if (v == null) {
            return '';
        }
        String s = String.valueOf(v);
        if (s.contains(',') || s.contains('"') || s.contains('\n') || s.contains('\r')) {
            s = '"' + s.replace('"', '""') + '"';
        }
        return s;
    }
}
