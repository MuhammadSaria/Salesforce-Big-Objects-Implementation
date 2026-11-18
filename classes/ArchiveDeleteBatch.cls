/**
 * Stage 3 (admin-approved): deletes ONLY the source records that are verified
 * to exist in the Big Object, then empties them from the Recycle Bin so the
 * storage is actually released.
 */
public with sharing class ArchiveDeleteBatch implements Database.Batchable<SObject>, Database.Stateful {
    static final Integer VERIFY_LIMIT = 2000;

    private Id jobId;
    private String objName;
    private Date fromD;
    private Date toD;

    private Integer deleted = 0;
    private Integer notDeleted = 0;
    private String errorLog = '';

    public ArchiveDeleteBatch(Id jobId, String objName, Date fromD, Date toD) {
        this.jobId = jobId;
        this.objName = objName;
        this.fromD = fromD;
        this.toD = toD;
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        Datetime fromDt = ArchiveService.startOf(fromD);
        Datetime toDtExcl = ArchiveService.endExclusive(toD);
        String name = ArchiveService.describe(objName).getName();
        String q = 'SELECT Id, CreatedDate FROM ' + name
            + ' WHERE CreatedDate >= :fromDt AND CreatedDate < :toDtExcl ORDER BY CreatedDate, Id';
        return Database.getQueryLocator(q);
    }

    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        String apiName = ArchiveService.describe(objName).getName();
        Datetime minDt = (Datetime) scope[0].get('CreatedDate');
        Datetime maxDt = (Datetime) scope[scope.size() - 1].get('CreatedDate');

        // Verify against the Big Object before touching the source.
        Set<String> archivedIds = new Set<String>();
        for (Archive_Record__b a : ArchiveStore.instance.read(apiName, minDt, maxDt, VERIFY_LIMIT)) {
            archivedIds.add(a.Record_Id__c);
        }

        List<Id> toDelete = new List<Id>();
        for (SObject r : scope) {
            String recId = String.valueOf(r.get('Id'));
            if (archivedIds.contains(recId)) {
                toDelete.add(r.Id);
            } else {
                notDeleted++;
                errorLog = ArchiveService.appendLog(errorLog, recId + ': not found in archive, NOT deleted');
            }
        }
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
            Database.emptyRecycleBin(purge);
        }
    }

    public void finish(Database.BatchableContext bc) {
        Map<String, Object> vals = new Map<String, Object>{
            'Deleted_Count__c' => deleted,
            'Failed_Count__c' => notDeleted,
            'Status__c' => 'Deleted'
        };
        if (!String.isBlank(errorLog)) {
            vals.put('Error_Log__c', errorLog);
        }
        ArchiveService.updateJob(jobId, vals);
    }
}
