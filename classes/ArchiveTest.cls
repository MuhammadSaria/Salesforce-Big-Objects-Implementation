@IsTest
private class ArchiveTest {
    /** In-memory replacement for the Big Object. */
    class MockStore extends ArchiveStore {
        public List<Archive_Record__b> rows = new List<Archive_Record__b>();
        public Boolean failWrites = false;

        public override List<String> write(List<Archive_Record__b> r) {
            List<String> errs = new List<String>();
            for (Archive_Record__b x : r) {
                if (failWrites) {
                    errs.add('forced failure');
                } else {
                    rows.add(x);
                    errs.add(null);
                }
            }
            return errs;
        }

        public override List<Archive_Record__b> read(String objName, Datetime fromDt, Datetime toDt, Integer maxRows) {
            List<Archive_Record__b> out = new List<Archive_Record__b>();
            for (Archive_Record__b x : rows) {
                if (x.Object_Name__c == objName && x.Created_Date__c >= fromDt && x.Created_Date__c <= toDt) {
                    out.add(x);
                }
            }
            return out;
        }

        public List<Archive_Link__b> links = new List<Archive_Link__b>();
        public Boolean failLinkWrites = false;

        public override List<String> writeLinks(List<Archive_Link__b> r) {
            List<String> errs = new List<String>();
            for (Archive_Link__b x : r) {
                if (failLinkWrites) {
                    errs.add('forced link failure');
                } else {
                    links.add(x);
                    errs.add(null);
                }
            }
            return errs;
        }

        public override List<String> deleteRows(List<Archive_Record__b> r) {
            List<String> errs = new List<String>();
            for (Archive_Record__b x : r) {
                for (Integer i = rows.size() - 1; i >= 0; i--) {
                    if (rows[i].Object_Name__c == x.Object_Name__c && rows[i].Created_Date__c == x.Created_Date__c
                        && rows[i].Record_Id__c == x.Record_Id__c) {
                        rows.remove(i);
                    }
                }
                errs.add(null);
            }
            return errs;
        }

        public override List<String> deleteLinks(List<Archive_Link__b> r) {
            List<String> errs = new List<String>();
            for (Archive_Link__b x : r) {
                for (Integer i = links.size() - 1; i >= 0; i--) {
                    if (links[i].Parent_Id__c == x.Parent_Id__c && links[i].Object_Name__c == x.Object_Name__c
                        && links[i].Created_Date__c == x.Created_Date__c && links[i].Record_Id__c == x.Record_Id__c) {
                        links.remove(i);
                    }
                }
                errs.add(null);
            }
            return errs;
        }

        public override List<Archive_Link__b> readLinks(
            String parentId, String objName, Datetime fromDt, Datetime toDt, Integer maxRows
        ) {
            List<Archive_Link__b> out = new List<Archive_Link__b>();
            for (Archive_Link__b x : links) {
                if (x.Parent_Id__c != parentId) {
                    continue;
                }
                if (objName != null && x.Object_Name__c != objName) {
                    continue;
                }
                if (objName != null && fromDt != null && (x.Created_Date__c < fromDt || x.Created_Date__c > toDt)) {
                    continue;
                }
                out.add(x);
            }
            return out;
        }
    }

    static MockStore setup(Integer taskCount) {
        ArchiveService.allowedOverride = new Set<String>{ 'task', 'event' };
        MockStore ms = new MockStore();
        ArchiveStore.instance = ms;
        List<Task> tasks = new List<Task>();
        for (Integer i = 0; i < taskCount; i++) {
            tasks.add(new Task(Subject = 'Archive me ' + i, Description = 'a,b "c"'));
        }
        insert tasks;
        return ms;
    }

    static Archive_Job__c newJob() {
        Archive_Job__c j = new Archive_Job__c(
            Object_Name__c = 'Task', From_Date__c = Date.today(), To_Date__c = Date.today(), Status__c = 'Backing Up');
        insert j;
        return j;
    }

    @IsTest
    static void estimateAndOptions() {
        setup(5);
        ArchiveController.EstimateResult r = ArchiveController.getEstimate('Task', Date.today(), Date.today());
        System.assertEquals(5, r.recordCount);
        System.assert(r.estimatedMb > 0);
        System.assertEquals(2, ArchiveController.getArchivableObjects().size());
    }

    @IsTest
    static void rejectsObjectsOutsideAllowList() {
        setup(1);
        try {
            ArchiveController.getEstimate('Account', Date.today(), Date.today());
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('not enabled'));
        }
    }

    @IsTest
    static void rejectsBadDates() {
        setup(1);
        try {
            ArchiveController.getEstimate('Task', Date.today(), Date.today().addDays(-1));
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('From date'));
        }
    }

    // NOTE: Test.startTest() may only be called once per test method, and chaining from
    // finish() is skipped in tests, so each stage is verified in its own test.

    @IsTest
    static void stage1_backupCreatesCsvFile() {
        setup(5);
        Id jobId;

        Test.startTest();
        jobId = ArchiveController.startArchive('Task', Date.today(), Date.today());
        Test.stopTest();

        Archive_Job__c job = ArchiveController.getJob(jobId);
        System.assertEquals('Backed Up', job.Status__c);
        System.assertEquals(5, job.Backed_Up_Count__c);
        System.assertEquals(1, ArchiveController.getBackupFiles(jobId).size());
    }

    @IsTest
    static void stage2_archiveCopiesToBigObjectAndViewerFindsIt() {
        MockStore ms = setup(5);
        Archive_Job__c job = newJob();

        Test.startTest();
        Database.executeBatch(new ArchiveBatch(job.Id, 'Task', Date.today(), Date.today()), 100);
        Test.stopTest();

        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Archived', r.Status__c);
        System.assertEquals(5, r.Archived_Count__c);
        System.assertEquals(5, ms.rows.size());

        List<ArchiveController.ArchivedRow> found =
            ArchiveController.searchArchive('Task', Date.today(), Date.today());
        System.assertEquals(5, found.size());
        System.assert(found[0].summary.startsWith('Archive me'));
    }

    @IsTest
    static void stage3_deleteRemovesOnlyVerifiedRecords() {
        MockStore ms = setup(5);
        // Seed the "archive" as if stage 2 had already run for these records.
        for (Task t : [SELECT Id, CreatedDate FROM Task]) {
            ms.rows.add(new Archive_Record__b(
                Object_Name__c = 'Task', Created_Date__c = t.CreatedDate, Record_Id__c = String.valueOf(t.Id), Data__c = '{}'));
        }
        Archive_Job__c job = newJob();
        job.Status__c = 'Archived';
        job.Archived_Count__c = 5;
        update job;

        Test.startTest();
        ArchiveController.startDelete(job.Id);
        Test.stopTest();

        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Deleted', r.Status__c);
        System.assertEquals(5, r.Deleted_Count__c);
        System.assertEquals(0, [SELECT COUNT() FROM Task]);
    }

    @IsTest
    static void deleteSkipsRecordsNotInArchive() {
        setup(3); // mock store stays empty => nothing verified
        Archive_Job__c job = newJob();

        Test.startTest();
        Database.executeBatch(new ArchiveDeleteBatch(job.Id, 'Task', Date.today(), Date.today()), 100);
        Test.stopTest();

        System.assertEquals(3, [SELECT COUNT() FROM Task], 'unverified records must NOT be deleted');
        System.assertEquals(3, ArchiveController.getJob(job.Id).Failed_Count__c);
    }

    @IsTest
    static void failedWriteIsCountedAndNotDeletable() {
        MockStore ms = setup(2);
        ms.failWrites = true;
        Archive_Job__c job = newJob();

        Test.startTest();
        Database.executeBatch(new ArchiveBatch(job.Id, 'Task', Date.today(), Date.today()), 100);
        Test.stopTest();

        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Failed', r.Status__c);
        System.assertEquals(2, r.Failed_Count__c);
        try {
            ArchiveController.startDelete(job.Id);
            System.assert(false, 'delete must be refused');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Archived status'));
        }
    }

    // ---------- restore ----------

    /** Copies every Task into the mock archive exactly like ArchiveBatch would. */
    static void seedArchive(MockStore ms, Id jobId) {
        for (Task t : [SELECT Id, Subject, Status, Priority, OwnerId, WhatId, ActivityDate, CreatedDate FROM Task]) {
            ms.rows.add(new Archive_Record__b(
                Object_Name__c = 'Task', Created_Date__c = t.CreatedDate, Record_Id__c = String.valueOf(t.Id),
                Job_Id__c = String.valueOf(jobId), Data__c = JSON.serialize(t.getPopulatedFieldsAsMap())));
        }
    }

    @IsTest
    static void restoreJobRecreatesDeletedRecords() {
        MockStore ms = setup(3);
        Archive_Job__c job = newJob();
        job.Status__c = 'Archived';
        update job;
        seedArchive(ms, job.Id);
        delete [SELECT Id FROM Task];

        Test.startTest();
        ArchiveController.startRestore(job.Id);
        Test.stopTest();

        System.assertEquals(3, [SELECT COUNT() FROM Task WHERE Legacy_Id__c != NULL]);
        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Restored', r.Status__c);
        System.assertEquals(3, r.Restored_Count__c);
    }

    @IsTest
    static void restoreSkipsRecordsWhoseOriginalStillExists() {
        MockStore ms = setup(3);
        Archive_Job__c job = newJob();
        job.Status__c = 'Archived';
        update job;
        seedArchive(ms, job.Id); // originals NOT deleted

        ArchiveRestoreService.Result r = ArchiveController.restoreDryRunJob(job.Id);
        System.assertEquals(3, r.originalStillExists);
        System.assertEquals(0, r.restored);
    }

    @IsTest
    static void restoreSelectedClearsMissingParentAndIsIdempotent() {
        MockStore ms = setup(0);
        Account a = new Account(Name = 'Parent');
        insert a;
        insert new Task(Subject = 'Child', WhatId = a.Id);
        Archive_Job__c job = newJob();
        seedArchive(ms, job.Id);
        List<String> ids = new List<String>();
        for (Archive_Record__b b : ms.rows) {
            ids.add(b.Record_Id__c);
        }
        delete [SELECT Id FROM Task];
        delete a;

        ArchiveRestoreService.Result dry = ArchiveController.dryRunSelected('Task', ids, Date.today(), Date.today());
        System.assertEquals(1, dry.restored);
        System.assertEquals(1, dry.warnings);
        System.assertEquals(0, [SELECT COUNT() FROM Task], 'dry run must not write anything');

        ArchiveRestoreService.Result real = ArchiveController.restoreSelected('Task', ids, Date.today(), Date.today());
        System.assertEquals(1, real.restored);
        System.assertEquals(null, [SELECT WhatId FROM Task].WhatId);

        ArchiveRestoreService.Result again = ArchiveController.restoreSelected('Task', ids, Date.today(), Date.today());
        System.assertEquals(0, again.restored);
        System.assertEquals(1, again.originalStillExists + again.alreadyRestored);
        System.assertEquals(1, [SELECT COUNT() FROM Task], 'no duplicates');
    }

    @IsTest
    static void restoreRejectsBadInput() {
        setup(1);
        try {
            ArchiveController.dryRunSelected('Task', new List<String>(), Date.today(), Date.today());
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Select at least one'));
        }
        Archive_Job__c job = newJob(); // status Backing Up => not restorable
        try {
            ArchiveController.startRestore(job.Id);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('can be restored'));
        }
    }

    @IsTest
    static void restoreEventConvertsDatetimeIntegerBoolean() {
        MockStore ms = setup(0);
        Event ev = new Event(Subject = 'Meeting', StartDateTime = Datetime.now(), DurationInMinutes = 30, IsAllDayEvent = false);
        insert ev;
        Event q = [SELECT Id, Subject, StartDateTime, DurationInMinutes, IsAllDayEvent, CreatedDate FROM Event];
        ms.rows.add(new Archive_Record__b(
            Object_Name__c = 'Event', Created_Date__c = q.CreatedDate, Record_Id__c = String.valueOf(q.Id),
            Data__c = JSON.serialize(q.getPopulatedFieldsAsMap())));
        delete q;

        ArchiveRestoreService.Result r = ArchiveController.restoreSelected(
            'Event', new List<String>{ String.valueOf(q.Id) }, Date.today(), Date.today());
        System.assertEquals(1, r.restored, String.join(r.messages, '; '));
        Event back = [SELECT DurationInMinutes, IsAllDayEvent FROM Event];
        System.assertEquals(30, back.DurationInMinutes);
        System.assertEquals(false, back.IsAllDayEvent);
    }

    @IsTest
    static void convertHandlesAllTypes() {
        System.assertEquals(Date.newInstance(2024, 1, 15), ArchiveRestoreService.convert(Schema.DisplayType.DATE, '2024-01-15'));
        System.assertEquals(Time.newInstance(10, 30, 5, 0), ArchiveRestoreService.convert(Schema.DisplayType.TIME, '10:30:05.000Z'));
        System.assertEquals(7, ArchiveRestoreService.convert(Schema.DisplayType.INTEGER, 7.0));
        System.assertEquals(7L, ArchiveRestoreService.convert(Schema.DisplayType.LONG, '7'));
        System.assertEquals(1.5, ArchiveRestoreService.convert(Schema.DisplayType.CURRENCY, 1.5));
        System.assertEquals(true, ArchiveRestoreService.convert(Schema.DisplayType.BOOLEAN, 'true'));
        System.assertEquals('x', ArchiveRestoreService.convert(Schema.DisplayType.STRING, 'x'));
    }

    @IsTest
    static void realStoreReadAndEmptyWrite() {
        // Exercises the real ArchiveStore without persisting anything
        // (Big Object writes are never rolled back, so we write an empty list).
        ArchiveStore real = new ArchiveStore();
        System.assertEquals(0, real.write(new List<Archive_Record__b>()).size());
        System.assertEquals(0, real.read('Task', Datetime.now().addYears(-50), Datetime.now().addYears(-49), 10).size());
        System.assertEquals(0, real.writeLinks(new List<Archive_Link__b>()).size());
        String pid = '001000000000000AAA';
        System.assertEquals(0, real.readLinks(pid, null, null, null, 10).size());
        System.assertEquals(0, real.readLinks(pid, 'Task', null, null, 10).size());
        System.assertEquals(0, real.readLinks(pid, 'Task', Datetime.now().addYears(-50), Datetime.now().addYears(-49), 10).size());
    }

    // ---------- parent links and the "Archived Related Records" component ----------

    /** Archives two Tasks of one Account (stage 2) and returns the account. */
    static Account archiveChildrenOfAccount(MockStore ms) {
        Account a = new Account(Name = 'Parent Co');
        insert a;
        insert new List<Task>{
            new Task(Subject = 'Child one', WhatId = a.Id),
            new Task(Subject = 'Child two', WhatId = a.Id)
        };
        Archive_Job__c job = newJob();
        Test.startTest();
        Database.executeBatch(new ArchiveBatch(job.Id, 'Task', Date.today(), Date.today()), 100);
        Test.stopTest();
        return a;
    }

    @IsTest
    static void stage2_writesOneParentLinkPerRecord() {
        MockStore ms = setup(0);
        Account a = archiveChildrenOfAccount(ms);
        System.assertEquals(2, ms.rows.size());
        System.assertEquals(2, ms.links.size(), 'WhatId and the auto-filled AccountId point to the same parent: one link each');
        System.assertEquals(String.valueOf(a.Id), ms.links[0].Parent_Id__c);
        System.assert(ms.links[0].Summary__c.startsWith('Child'));
    }

    @IsTest
    static void failedLinkWriteIsLoggedButRecordStaysArchived() {
        MockStore ms = setup(0);
        ms.failLinkWrites = true;
        Account a = new Account(Name = 'Parent Co');
        insert a;
        insert new Task(Subject = 'Child', WhatId = a.Id);
        Archive_Job__c job = newJob();
        Test.startTest();
        Database.executeBatch(new ArchiveBatch(job.Id, 'Task', Date.today(), Date.today()), 100);
        Test.stopTest();
        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Archived', r.Status__c);
        System.assertEquals(1, r.Archived_Count__c);
        System.assert(r.Error_Log__c.contains('LINK:'));
    }

    @IsTest
    static void relatedSearchFiltersAndRestoreWorks() {
        MockStore ms = setup(0);
        Account a = archiveChildrenOfAccount(ms);
        delete [SELECT Id FROM Task]; // the children are now "deleted"

        List<ArchiveRelatedController.RelatedRow> all =
            ArchiveRelatedController.searchRelated(a.Id, null, null, null, null);
        System.assertEquals(2, all.size());
        System.assertEquals('Archived', all[0].status);

        System.assertEquals(2, ArchiveRelatedController.searchRelated(a.Id, 'Task', Date.today(), Date.today(), null).size());
        System.assertEquals(2, ArchiveRelatedController.searchRelated(a.Id, null, Date.today(), Date.today(), null).size());
        System.assertEquals(0, ArchiveRelatedController.searchRelated(a.Id, null, Date.today().addDays(-5), Date.today().addDays(-4), null).size());
        System.assertEquals(1, ArchiveRelatedController.searchRelated(a.Id, null, null, null, 'ONE').size());
        System.assertEquals(0, ArchiveRelatedController.searchRelated(a.Id, null, null, null, 'zzz').size());

        List<String> keys = new List<String>{ all[0].key };
        ArchiveRestoreService.Result dry = ArchiveRelatedController.dryRunRestore(keys);
        System.assertEquals(1, dry.restored);
        System.assertEquals(0, [SELECT COUNT() FROM Task], 'dry run must not write');

        ArchiveRestoreService.Result real = ArchiveRelatedController.restoreRelated(keys);
        System.assertEquals(1, real.restored, String.join(real.messages, '; '));
        System.assertEquals(1, [SELECT COUNT() FROM Task WHERE WhatId = :a.Id], 'back under its parent');

        System.assertEquals(1, [SELECT COUNT() FROM AsyncApexJob WHERE ApexClass.Name = 'ArchivePurgeJob'],
            'a purge of the restored record was queued');
        // Run what the queued job does (a queueable cannot run here: Test.startTest was already used).
        ArchivePurgeJob.purge(
            new List<Archive_Record__b>{ new Archive_Record__b(Object_Name__c = 'Task',
                Created_Date__c = all[0].createdDate, Record_Id__c = all[0].recordId) },
            new List<Archive_Link__b>{ new Archive_Link__b(Parent_Id__c = String.valueOf(a.Id),
                Object_Name__c = 'Task', Created_Date__c = all[0].createdDate, Record_Id__c = all[0].recordId) });
        System.assertEquals(1, ms.rows.size(), 'the restored record left the archive');
        System.assertEquals(1, ms.links.size(), 'and so did its link row');
        List<ArchiveRelatedController.RelatedRow> left = ArchiveRelatedController.searchRelated(a.Id, null, null, null, null);
        System.assertEquals(1, left.size());
        System.assertEquals(all[1].key, left[0].key);
    }

    @IsTest
    static void relatedSearchHidesAndPurgesRecordsRestoredEarlier() {
        MockStore ms = setup(0);
        Account a = archiveChildrenOfAccount(ms);
        String firstId = ms.rows[0].Record_Id__c; // restored by some other route; the other still exists
        delete [SELECT Id FROM Task WHERE Id = :firstId];
        insert new Task(Subject = 'back', WhatId = a.Id, Legacy_Id__c = firstId);

        List<ArchiveRelatedController.RelatedRow> shown =
            ArchiveRelatedController.searchRelated(a.Id, null, null, null, null);
        System.assertEquals(0, shown.size(), 'existing / restored records are not listed');
        System.assertEquals(1, ms.rows.size(), 'the restored one was removed from the archive');
    }

    @IsTest
    static void purgeJobRemovesRowsAndLinks() {
        MockStore ms = setup(0);
        Account a = archiveChildrenOfAccount(ms);
        List<Archive_Record__b> restored = new List<Archive_Record__b>{ ms.rows[0] };
        Archive_Link__b l = ms.links[0];
        new ArchivePurgeJob(
            new List<Archive_Record__b>{ new Archive_Record__b(Object_Name__c = 'Task',
                Created_Date__c = restored[0].Created_Date__c, Record_Id__c = restored[0].Record_Id__c) },
            new List<Archive_Link__b>{ new Archive_Link__b(Parent_Id__c = l.Parent_Id__c, Object_Name__c = 'Task',
                Created_Date__c = l.Created_Date__c, Record_Id__c = l.Record_Id__c) }
        ).execute(null);
        ArchivePurgeJob.enqueueFor('Task', restored); // queues without error
        System.assertEquals(1, ms.rows.size());
        System.assertEquals(1, ms.links.size());
        ArchivePurgeJob.enqueueFor('Task', new List<Archive_Record__b>()); // nothing to do
    }

    @IsTest
    static void relatedRejectsBadInput() {
        setup(0);
        Account a = new Account(Name = 'P');
        insert a;
        try {
            ArchiveRelatedController.searchRelated(null, null, null, null, null);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('No parent'));
        }
        try {
            ArchiveRelatedController.searchRelated(a.Id, null, Date.today(), null, null);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('both From and To'));
        }
        try {
            ArchiveRelatedController.searchRelated(a.Id, 'Account', null, null, null);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('not enabled'));
        }
        try {
            ArchiveRelatedController.dryRunRestore(new List<String>());
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Select at least one'));
        }
        List<String> tooMany = new List<String>();
        for (Integer i = 0; i < 51; i++) {
            tooMany.add('Task|0|' + i);
        }
        try {
            ArchiveRelatedController.restoreRelated(tooMany);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('at most'));
        }
        ArchiveRestoreService.Result missing = ArchiveRelatedController.dryRunRestore(
            new List<String>{ 'Task|' + Datetime.now().getTime() + '|00T000000000000AAA' });
        System.assertEquals(1, missing.failed);
    }

    // ---------- cleanup of restored archive rows ----------

    static List<String> seedArchiveWithLinks(MockStore ms, Id jobId, Account parent) {
        seedArchive(ms, jobId);
        List<String> ids = new List<String>();
        for (Archive_Record__b b : ms.rows) {
            ids.add(b.Record_Id__c);
            ms.links.add(new Archive_Link__b(
                Parent_Id__c = String.valueOf(parent.Id), Object_Name__c = 'Task',
                Created_Date__c = b.Created_Date__c, Record_Id__c = b.Record_Id__c));
        }
        return ids;
    }

    @IsTest
    static void cleanupRemovesOnlyOldRestoredRowsAndTheirLinks() {
        MockStore ms = setup(0);
        Account a = new Account(Name = 'Parent');
        insert a;
        insert new List<Task>{ new Task(Subject = 'One', WhatId = a.Id), new Task(Subject = 'Two', WhatId = a.Id) };
        Archive_Job__c job = newJob();
        List<String> ids = seedArchiveWithLinks(ms, job.Id, a);
        delete [SELECT Id FROM Task];

        // Restore only the first record, then make that restored copy look 40 days old.
        insert new Task(Subject = 'One', WhatId = a.Id, Legacy_Id__c = ids[0]); // restored earlier
        Test.setCreatedDate([SELECT Id FROM Task WHERE Legacy_Id__c = :ids[0]].Id, Datetime.now().addDays(-40));
        job.Status__c = 'Restored';
        update job;

        ArchiveCleanupService.Result dry = ArchiveController.cleanupDryRunJob(job.Id, 30);
        System.assertEquals(2, dry.total);
        System.assertEquals(1, dry.purged);
        System.assertEquals(1, dry.notRestored);
        System.assertEquals(2, ms.rows.size(), 'dry run must not remove anything');

        Test.startTest();
        ArchiveController.startCleanup(job.Id, 30);
        Test.stopTest();

        System.assertEquals(1, ms.rows.size());
        System.assertEquals(ids[1], ms.rows[0].Record_Id__c, 'the record that was NOT restored must be kept');
        System.assertEquals(1, ms.links.size());
        System.assertEquals(ids[1], ms.links[0].Record_Id__c);
        Archive_Job__c r = ArchiveController.getJob(job.Id);
        System.assertEquals('Restored', r.Status__c, 'status goes back to what it was');
        System.assertEquals(1, r.Purged_Count__c);
        System.assert(r.Error_Log__c.contains('CLEANUP:'));
        System.assertEquals(1, [SELECT COUNT() FROM Task], 'the restored record in Salesforce is untouched');
    }

    @IsTest
    static void cleanupKeepsRecentlyRestoredAndUnrestoredRows() {
        MockStore ms = setup(0);
        Account a = new Account(Name = 'Parent');
        insert a;
        insert new List<Task>{ new Task(Subject = 'One', WhatId = a.Id), new Task(Subject = 'Two', WhatId = a.Id) };
        Archive_Job__c job = newJob();
        List<String> ids = seedArchiveWithLinks(ms, job.Id, a);
        delete [SELECT Id FROM Task];
        insert new Task(Subject = 'One', WhatId = a.Id, Legacy_Id__c = ids[0]); // just restored
        job.Status__c = 'Deleted';
        update job;

        ArchiveCleanupService.Result dry = ArchiveController.cleanupDryRunJob(job.Id, 30);
        System.assertEquals(0, dry.purged);
        System.assertEquals(1, dry.tooRecent);
        System.assertEquals(1, dry.notRestored);

        Test.startTest();
        ArchiveController.startCleanup(job.Id, 30);
        Test.stopTest();

        System.assertEquals(2, ms.rows.size(), 'nothing may be removed');
        System.assertEquals(2, ms.links.size());
        System.assertEquals('Deleted', ArchiveController.getJob(job.Id).Status__c);
    }

    @IsTest
    static void cleanupKeepsArchiveWhenRestoredCopyWasDeletedAgain() {
        MockStore ms = setup(0);
        Archive_Job__c job = newJob();
        insert new Task(Subject = 'One');
        seedArchive(ms, job.Id);
        String id = ms.rows[0].Record_Id__c;
        delete [SELECT Id FROM Task];
        insert new Task(Subject = 'One', Legacy_Id__c = id); // restored earlier
        delete [SELECT Id FROM Task]; // restored copy deleted again: the archive is the only copy
        job.Status__c = 'Restored';
        update job;

        ArchiveCleanupService.Result dry = ArchiveController.cleanupDryRunJob(job.Id, 1);
        System.assertEquals(0, dry.purged);
        System.assertEquals(1, dry.notRestored);
    }

    @IsTest
    static void cleanupRejectsBadInput() {
        setup(0);
        Archive_Job__c job = newJob(); // status Backing Up
        try {
            ArchiveController.cleanupDryRunJob(job.Id, 30);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Deleted or Restored'));
        }
        job.Status__c = 'Restored';
        update job;
        try {
            ArchiveController.startCleanup(job.Id, 0);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('between 1 and'));
        }
        try {
            ArchiveController.cleanupDryRunJob(job.Id, 5000);
            System.assert(false, 'should have thrown');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('between 1 and'));
        }
        System.assertEquals('Restored', ArchiveController.getJob(job.Id).Status__c, 'a refused request changes nothing');
    }

    @IsTest
    static void realStoreDeleteWithEmptyList() {
        ArchiveStore real = new ArchiveStore();
        System.assertEquals(0, real.deleteRows(new List<Archive_Record__b>()).size());
        System.assertEquals(0, real.deleteLinks(new List<Archive_Link__b>()).size());
        // Note: deleting a row that does not exist makes the platform throw an uncatchable
        // "Internal Salesforce.com Query Error" in tests, so only empty lists are used here.
    }

    @IsTest
    static void summarizeFallsBack() {
        System.assertEquals('', ArchiveController.summarize(null));
        System.assertEquals('x', ArchiveController.summarize('{"Name":"x"}'));
        System.assertEquals('not json', ArchiveController.summarize('not json'));
    }
}
