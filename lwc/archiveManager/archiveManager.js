import { LightningElement, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getArchivableObjects from '@salesforce/apex/ArchiveController.getArchivableObjects';
import getEstimate from '@salesforce/apex/ArchiveController.getEstimate';
import startArchive from '@salesforce/apex/ArchiveController.startArchive';
import startDelete from '@salesforce/apex/ArchiveController.startDelete';
import getJob from '@salesforce/apex/ArchiveController.getJob';
import getRecentJobs from '@salesforce/apex/ArchiveController.getRecentJobs';
import getBackupFiles from '@salesforce/apex/ArchiveController.getBackupFiles';
import restoreDryRunJob from '@salesforce/apex/ArchiveController.restoreDryRunJob';
import startRestore from '@salesforce/apex/ArchiveController.startRestore';

const ACTIVE = ['Pending', 'Backing Up', 'Archiving', 'Deleting', 'Restoring'];
const POLL_MS = 5000;

export default class ArchiveManager extends LightningElement {
    objectOptions = [];
    selectedObject;
    fromDate;
    toDate;

    estimate;
    restoreResult;
    job;
    files = [];
    jobs = [];

    showModal = false;
    modalMode; // 'archive' | 'delete'
    isBusy = false;
    pollHandle;

    jobColumns = [
        { label: 'Job', fieldName: 'Name', initialWidth: 90 },
        { label: 'Object', fieldName: 'Object_Name__c' },
        { label: 'From', fieldName: 'From_Date__c', type: 'date-local' },
        { label: 'To', fieldName: 'To_Date__c', type: 'date-local' },
        { label: 'Records', fieldName: 'Record_Count__c', type: 'number' },
        { label: 'Status', fieldName: 'Status__c' },
        { label: 'Archived', fieldName: 'Archived_Count__c', type: 'number' },
        { label: 'Deleted', fieldName: 'Deleted_Count__c', type: 'number' },
        { label: 'Restored', fieldName: 'Restored_Count__c', type: 'number' },
        { type: 'button', typeAttributes: { label: 'Track', name: 'track', variant: 'base' } }
    ];

    @wire(getArchivableObjects)
    wiredObjects({ data, error }) {
        if (data) {
            this.objectOptions = data.map((o) => ({ label: o.label, value: o.value }));
        } else if (error) {
            this.toast('Error', this.msg(error), 'error');
        }
    }

    connectedCallback() {
        this.loadJobs();
    }

    disconnectedCallback() {
        this.stopPolling();
    }

    // ---------- getters ----------
    get calcDisabled() {
        return !this.selectedObject || !this.fromDate || !this.toDate || this.isBusy;
    }
    get isArchiveModal() {
        return this.modalMode === 'archive';
    }
    get isDeleteModal() {
        return this.modalMode === 'delete';
    }
    get isRestoreModal() {
        return this.modalMode === 'restore';
    }
    get modalTitle() {
        if (this.isRestoreModal) return 'Confirm Restore';
        return this.isArchiveModal ? 'Confirm Archive' : 'Confirm Delete from Source';
    }
    get confirmLabel() {
        if (this.isRestoreModal) return 'Restore Now';
        return this.isArchiveModal ? 'Backup & Archive' : 'Delete Now';
    }
    get confirmVariant() {
        if (this.isRestoreModal) return 'brand';
        return this.isArchiveModal ? 'brand' : 'destructive';
    }
    get canRestore() {
        return this.job && ['Archived', 'Deleted', 'Restored'].includes(this.job.Status__c);
    }
    get restoreMessages() {
        return ((this.restoreResult && this.restoreResult.messages) || []).map((text, i) => ({ key: i, text }));
    }
    get canDelete() {
        return this.job && this.job.Status__c === 'Archived' && this.job.Archived_Count__c > 0;
    }
    get hasFiles() {
        return this.files.length > 0;
    }

    // ---------- handlers ----------
    handleObjectChange(e) {
        this.selectedObject = e.detail.value;
    }
    handleFromChange(e) {
        this.fromDate = e.target.value;
    }
    handleToChange(e) {
        this.toDate = e.target.value;
    }

    async handleCalculate() {
        this.isBusy = true;
        try {
            this.estimate = await getEstimate({
                objectName: this.selectedObject,
                fromDate: this.fromDate,
                toDate: this.toDate
            });
            if (this.estimate.recordCount === 0) {
                this.toast('Nothing to archive', 'No records found in this date range.', 'info');
            } else {
                this.modalMode = 'archive';
                this.showModal = true;
            }
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isBusy = false;
        }
    }

    openDeleteModal() {
        this.modalMode = 'delete';
        this.showModal = true;
    }

    async openRestoreModal() {
        this.isBusy = true;
        try {
            this.restoreResult = await restoreDryRunJob({ jobId: this.job.Id });
            this.modalMode = 'restore';
            this.showModal = true;
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isBusy = false;
        }
    }

    closeModal() {
        this.showModal = false;
    }

    async handleConfirm() {
        this.isBusy = true;
        try {
            if (this.isArchiveModal) {
                const jobId = await startArchive({
                    objectName: this.selectedObject,
                    fromDate: this.fromDate,
                    toDate: this.toDate
                });
                this.toast('Started', 'Backup and archive job started.', 'success');
                this.showModal = false;
                await this.trackJob(jobId);
            } else if (this.isRestoreModal) {
                await startRestore({ jobId: this.job.Id });
                this.toast('Started', 'Restore job started.', 'success');
                this.showModal = false;
                await this.trackJob(this.job.Id);
            } else {
                await startDelete({ jobId: this.job.Id });
                this.toast('Started', 'Delete job started.', 'success');
                this.showModal = false;
                await this.trackJob(this.job.Id);
            }
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isBusy = false;
            this.loadJobs();
        }
    }

    handleRowAction(e) {
        this.trackJob(e.detail.row.Id);
    }

    // ---------- data ----------
    async loadJobs() {
        try {
            this.jobs = await getRecentJobs();
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        }
    }

    async trackJob(jobId) {
        this.stopPolling();
        await this.refreshJob(jobId);
        if (this.job && ACTIVE.includes(this.job.Status__c)) {
            this.pollHandle = setInterval(() => this.refreshJob(jobId), POLL_MS);
        }
    }

    async refreshJob(jobId) {
        try {
            this.job = await getJob({ jobId });
            const f = await getBackupFiles({ jobId });
            this.files = f.map((x) => ({
                ...x,
                url: '/sfc/servlet.shepherd/document/download/' + x.documentId
            }));
            if (!ACTIVE.includes(this.job.Status__c)) {
                this.stopPolling();
                this.loadJobs();
            }
        } catch (e) {
            this.stopPolling();
            this.toast('Error', this.msg(e), 'error');
        }
    }

    stopPolling() {
        if (this.pollHandle) {
            clearInterval(this.pollHandle);
            this.pollHandle = null;
        }
    }

    // ---------- utils ----------
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
    msg(e) {
        return (e && e.body && e.body.message) || (e && e.message) || 'Unknown error';
    }
}
