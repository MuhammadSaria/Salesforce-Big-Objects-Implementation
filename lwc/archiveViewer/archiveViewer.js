import { LightningElement, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getArchivableObjects from '@salesforce/apex/ArchiveController.getArchivableObjects';
import searchArchive from '@salesforce/apex/ArchiveController.searchArchive';
import dryRunSelected from '@salesforce/apex/ArchiveController.dryRunSelected';
import restoreSelected from '@salesforce/apex/ArchiveController.restoreSelected';

const LIMIT = 200;

export default class ArchiveViewer extends LightningElement {
    objectOptions = [];
    selectedObject;
    fromDate;
    toDate;
    rows = [];
    searched = false;
    isLoading = false;
    selectedJson;
    selectedId;
    selectedIds = [];
    showRestore = false;
    restoreResult;

    columns = [
        { label: 'Source Record Id', fieldName: 'recordId' },
        { label: 'Created Date', fieldName: 'createdDate', type: 'date', typeAttributes: {
            year: 'numeric', month: 'short', day: '2-digit', hour: '2-digit', minute: '2-digit' } },
        { label: 'Summary', fieldName: 'summary' },
        { type: 'button', typeAttributes: { label: 'View JSON', name: 'view', variant: 'base' } }
    ];

    @wire(getArchivableObjects)
    wiredObjects({ data }) {
        if (data) {
            this.objectOptions = data.map((o) => ({ label: o.label, value: o.value }));
        }
    }

    get searchDisabled() {
        return !this.selectedObject || !this.fromDate || !this.toDate || this.isLoading;
    }
    get maybeTruncated() {
        return this.rows.length >= LIMIT;
    }
    get selectedCount() {
        return this.selectedIds.length;
    }
    get restoreDisabled() {
        return this.selectedIds.length === 0 || this.isLoading;
    }
    get restoreMessages() {
        return ((this.restoreResult && this.restoreResult.messages) || []).map((text, i) => ({ key: i, text }));
    }

    handleObjectChange(e) {
        this.selectedObject = e.detail.value;
    }
    handleFromChange(e) {
        this.fromDate = e.target.value;
    }
    handleToChange(e) {
        this.toDate = e.target.value;
    }

    async handleSearch() {
        this.isLoading = true;
        try {
            this.selectedIds = [];
            this.rows = await searchArchive({
                objectName: this.selectedObject,
                fromDate: this.fromDate,
                toDate: this.toDate
            });
            this.searched = true;
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    handleSelection(e) {
        this.selectedIds = e.detail.selectedRows.map((r) => r.recordId);
    }

    handleRowAction(e) {
        const row = e.detail.row;
        this.selectedId = row.recordId;
        try {
            this.selectedJson = JSON.stringify(JSON.parse(row.json), null, 2);
        } catch (err) {
            this.selectedJson = row.json;
        }
    }

    closeJson() {
        this.selectedJson = null;
        this.selectedId = null;
    }

    async handleRestoreClick() {
        this.isLoading = true;
        try {
            this.restoreResult = await dryRunSelected(this.restoreParams());
            this.showRestore = true;
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    closeRestore() {
        this.showRestore = false;
    }

    async handleRestoreConfirm() {
        this.isLoading = true;
        try {
            const r = await restoreSelected(this.restoreParams());
            this.showRestore = false;
            const variant = r.failed > 0 ? 'warning' : 'success';
            this.toast('Restore finished',
                `Restored ${r.restored}, warnings ${r.warnings}, skipped ${r.alreadyRestored + r.originalStillExists}, failed ${r.failed}.` +
                (r.messages && r.messages.length ? ' ' + r.messages[0] : ''), variant);
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    restoreParams() {
        return {
            objectName: this.selectedObject,
            recordIds: this.selectedIds,
            fromDate: this.fromDate,
            toDate: this.toDate
        };
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
    msg(e) {
        return (e && e.body && e.body.message) || (e && e.message) || 'Unknown error';
    }
}
