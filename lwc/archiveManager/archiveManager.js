import { LightningElement, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getArchivableObjects from '@salesforce/apex/ArchiveController.getArchivableObjects';
import getFilterableFields from '@salesforce/apex/ArchiveController.getFilterableFields';
import getEstimate from '@salesforce/apex/ArchiveController.getEstimate';
import startArchive from '@salesforce/apex/ArchiveController.startArchive';
import startDelete from '@salesforce/apex/ArchiveController.startDelete';
import getJob from '@salesforce/apex/ArchiveController.getJob';
import getRecentJobs from '@salesforce/apex/ArchiveController.getRecentJobs';
import getBackupFiles from '@salesforce/apex/ArchiveController.getBackupFiles';
import startRestore from '@salesforce/apex/ArchiveController.startRestore';
import cleanupDryRunJob from '@salesforce/apex/ArchiveController.cleanupDryRunJob';
import startCleanup from '@salesforce/apex/ArchiveController.startCleanup';
import resetStuckJob from '@salesforce/apex/ArchiveController.resetStuckJob';

const ACTIVE = ['Pending', 'Selecting', 'Backing Up', 'Archiving', 'Cleaning Manifest', 'Deleting', 'Restoring', 'Cleaning Up'];
const DEFAULT_CLEANUP_DAYS = 30;
const FIELD_OPTIONS_LIMIT = 30;
// The archive cleanup step is built and deployed on the server, but its button is hidden for now.
// Set this to true to show "Clean up restored records" again.
const SHOW_CLEANUP = false;
const POLL_MS = 5000;

const OPERATOR_LABELS = {
    equals: '=',
    notEquals: '!=',
    contains: 'contains',
    startsWith: 'starts with',
    greaterThan: '>',
    lessThan: '<',
    greaterOrEqual: '>=',
    lessOrEqual: '<=',
    in: 'IN',
    notIn: 'NOT IN',
    isNull: 'is blank',
    isNotNull: 'is not blank'
};

const OPERATOR_OPTIONS = {
    text: [
        { label: 'Equals', value: 'equals' },
        { label: 'Does not equal', value: 'notEquals' },
        { label: 'Contains', value: 'contains' },
        { label: 'Starts with', value: 'startsWith' },
        { label: 'In (multiple values)', value: 'in' },
        { label: 'Not in (multiple values)', value: 'notIn' },
        { label: 'Is blank', value: 'isNull' },
        { label: 'Is not blank', value: 'isNotNull' }
    ],
    comparable: [
        { label: 'Equals', value: 'equals' },
        { label: 'Does not equal', value: 'notEquals' },
        { label: 'Greater than', value: 'greaterThan' },
        { label: 'Less than', value: 'lessThan' },
        { label: 'At least', value: 'greaterOrEqual' },
        { label: 'At most', value: 'lessOrEqual' },
        { label: 'In (comma-separated)', value: 'in' },
        { label: 'Not in (comma-separated)', value: 'notIn' },
        { label: 'Is blank', value: 'isNull' },
        { label: 'Is not blank', value: 'isNotNull' }
    ],
    simple: [
        { label: 'Equals', value: 'equals' },
        { label: 'Does not equal', value: 'notEquals' },
        { label: 'In (comma-separated)', value: 'in' },
        { label: 'Not in (comma-separated)', value: 'notIn' },
        { label: 'Is blank', value: 'isNull' },
        { label: 'Is not blank', value: 'isNotNull' }
    ],
    boolean: [
        { label: 'Equals', value: 'equals' },
        { label: 'Does not equal', value: 'notEquals' }
    ]
};

const LOGIC_OPTIONS = [
    { label: 'All conditions match (AND)', value: 'AND' },
    { label: 'Any condition matches (OR)', value: 'OR' },
    { label: 'Custom logic (e.g. (1 OR 2) AND 3)', value: 'CUSTOM' }
];

export default class ArchiveManager extends LightningElement {
    objectOptions = [];
    selectedObject;
    fromDate;
    toDate;
    filterableFields = [];
    filterRows = [];
    logicMode = 'AND';
    customLogic = '';
    filterLoadError;
    isLoadingFields = false;
    archiveRequest;
    nextFilterId = 1;

    estimate;
    cleanupResult;
    cleanupDays = DEFAULT_CLEANUP_DAYS;
    job;
    files = [];
    jobs = [];

    showModal = false;
    modalMode; // 'archive' | 'delete' | 'restore' | 'cleanup' | 'reset'
    isBusy = false;
    isRefreshing = false;
    trackedJobId = null;
    pollHandle;

    logicOptions = LOGIC_OPTIONS;

    previewColumns = [
        { label: 'Record Id', fieldName: 'recordId', initialWidth: 185 },
        {
            label: 'Created Date', fieldName: 'createdDate', type: 'date', initialWidth: 170,
            typeAttributes: { year: 'numeric', month: 'short', day: '2-digit', hour: '2-digit', minute: '2-digit' }
        },
        { label: 'Summary', fieldName: 'summary' }
    ];

    jobColumns = [
        {
            label: 'Job',
            fieldName: 'recordUrl',
            type: 'url',
            initialWidth: 100,
            typeAttributes: { label: { fieldName: 'Name' }, target: '_self' }
        },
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
        if (!this.selectedObject || this.isBusy) {
            return true;
        }
        const hasDates = Boolean(this.fromDate && this.toDate);
        const hasFilters = this.filterRows.length > 0;
        return !hasDates && !hasFilters;
    }
    get filterAddDisabled() {
        return this.isBusy || this.isLoadingFields || Boolean(this.filterLoadError);
    }
    get showLogicSelector() {
        return this.filterRows.length > 1;
    }
    get isCustomLogic() {
        return this.logicMode === 'CUSTOM';
    }
    get previewRows() {
        return (this.estimate && this.estimate.previewRows) || [];
    }
    get hasPreviewRows() {
        return this.previewRows.length > 0;
    }
    get hasArchiveModalDates() {
        return Boolean(this.archiveRequest && this.archiveRequest.fromDate && this.archiveRequest.toDate);
    }
    get archiveModalDateSummary() {
        return this.hasArchiveModalDates
            ? `${this.archiveRequest.fromDate} to ${this.archiveRequest.toDate}`
            : '';
    }
    get archiveModalFilterSummary() {
        return this.archiveRequest ? this.formatFilterSummary(this.archiveRequest.filtersJson) : '';
    }
    get jobRecordUrl() {
        return this.job ? `/${this.job.Id}` : '';
    }
    get jobDateSummary() {
        if (!this.job) return '';
        if (this.job.From_Date__c && this.job.To_Date__c) {
            return `${this.job.From_Date__c} to ${this.job.To_Date__c}`;
        }
        return 'Filter-only (dates pending)';
    }
    get jobFilterSummary() {
        return this.job ? this.formatFilterSummary(this.job.Filter_JSON__c) : '';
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
    get isCleanupModal() {
        return this.modalMode === 'cleanup';
    }
    get isResetModal() {
        return this.modalMode === 'reset';
    }
    get canResetStuckJob() {
        return this.job && ACTIVE.includes(this.job.Status__c);
    }
    get canCleanup() {
        return SHOW_CLEANUP && this.job && ['Deleted', 'Restored'].includes(this.job.Status__c);
    }
    get cleanupMessages() {
        return ((this.cleanupResult && this.cleanupResult.messages) || []).map((text, i) => ({ key: i, text }));
    }
    get cleanupConfirmDisabled() {
        return this.isBusy || !this.cleanupResult || this.cleanupResult.purged === 0;
    }
    get modalTitle() {
        if (this.isRestoreModal) return 'Restore Archived Records';
        if (this.isCleanupModal) return 'Confirm Archive Cleanup';
        if (this.isResetModal) return 'Reset Stuck Job';
        return this.isArchiveModal ? 'Archive review' : 'Confirm Delete from Source';
    }
    get confirmLabel() {
        if (this.isRestoreModal) return 'Restore All';
        if (this.isCleanupModal) return 'Remove Archive Copies';
        if (this.isResetModal) return 'Reset Job';
        return this.isArchiveModal ? 'Backup & Archive' : 'Delete Now';
    }
    get confirmVariant() {
        if (this.isRestoreModal || this.isResetModal) return 'brand';
        return this.isArchiveModal ? 'brand' : 'destructive';
    }
    get confirmDisabled() {
        return this.isCleanupModal ? this.cleanupConfirmDisabled : this.isBusy;
    }
    get canRestore() {
        return this.job && ['Archived', 'Deleted', 'Restored'].includes(this.job.Status__c);
    }
    get restoreReadyCount() {
        if (!this.job) return 0;
        const deleted = this.job.Deleted_Count__c || 0;
        const restored = this.job.Restored_Count__c || 0;
        return Math.max(0, deleted - restored);
    }
    get restoreUnchangedCount() {
        if (!this.job) return 0;
        const archived = this.job.Archived_Count__c || 0;
        const deleted = this.job.Deleted_Count__c || 0;
        return Math.max(0, archived - deleted);
    }
    get canDelete() {
        return this.job && this.job.Status__c === 'Archived' && this.job.Archived_Count__c > 0;
    }
    get hasFiles() {
        return this.files.length > 0;
    }

    // ---------- handlers ----------
    async handleObjectChange(e) {
        this.selectedObject = e.detail.value;
        this.filterRows = [];
        this.logicMode = 'AND';
        this.customLogic = '';
        this.filterableFields = [];
        this.filterLoadError = null;
        this.isLoadingFields = true;
        this.archiveRequest = null;
        try {
            this.filterableFields = await getFilterableFields({ objectName: this.selectedObject });
        } catch (error) {
            this.filterLoadError = this.msg(error);
            this.toast('Filter fields unavailable', this.filterLoadError, 'error');
        } finally {
            this.isLoadingFields = false;
        }
    }
    handleFromChange(e) {
        this.fromDate = e.target.value || null;
    }
    handleToChange(e) {
        this.toDate = e.target.value || null;
    }
    handleLogicModeChange(e) {
        this.logicMode = e.detail.value;
    }
    handleCustomLogicChange(e) {
        this.customLogic = e.target.value;
    }

    handleAddFilter() {
        const { options, limitHint } = this.getFieldOptions('');
        const nextRow = this.decorateRow({
            id: this.nextFilterId++,
            fieldName: '',
            fieldType: '',
            fieldDisplay: '',
            isDropdownOpen: false,
            fieldOptions: options,
            fieldLimitHint: limitHint,
            noFieldOptions: options.length === 0,
            operator: '',
            value: '',
            multiValues: [],
            operatorOptions: [],
            valueOptions: [],
            baseInputType: 'text',
            isPicklist: false,
            isBoolean: false
        }, this.filterRows.length);
        this.filterRows = [...this.filterRows, nextRow];
    }

    handleFieldFocus(e) {
        const rowId = Number(e.currentTarget.dataset.rowId);
        const row = this.filterRows.find((r) => r.id === rowId);
        const search = row && row.fieldName ? '' : ((row && row.fieldDisplay) || '');
        const { options, limitHint } = this.getFieldOptions(search);
        this.updateFilterRow(rowId, {
            isDropdownOpen: true,
            fieldOptions: options,
            fieldLimitHint: limitHint,
            noFieldOptions: options.length === 0
        });
    }

    handleFieldInput(e) {
        const rowId = Number(e.currentTarget.dataset.rowId);
        const fieldDisplay = e.target.value || '';
        const { options, limitHint } = this.getFieldOptions(fieldDisplay);
        this.updateFilterRow(rowId, {
            fieldDisplay,
            fieldName: '',
            isDropdownOpen: true,
            fieldOptions: options,
            fieldLimitHint: limitHint,
            noFieldOptions: options.length === 0
        });
    }

    handleFieldBlur(e) {
        const rowId = Number(e.currentTarget.dataset.rowId);
        const row = this.filterRows.find((r) => r.id === rowId);
        if (!row) return;
        if (row.fieldName) {
            const field = this.filterableFields.find((item) => item.value === row.fieldName);
            this.updateFilterRow(rowId, {
                isDropdownOpen: false,
                fieldDisplay: field ? field.label : row.fieldDisplay
            });
            return;
        }
        const typed = (row.fieldDisplay || '').trim().toLowerCase();
        if (typed) {
            const exact = this.filterableFields.find(
                (item) => item.label.toLowerCase() === typed || item.value.toLowerCase() === typed
            );
            if (exact) {
                this.selectFieldByName(rowId, exact.value);
                return;
            }
        }
        this.updateFilterRow(rowId, {
            isDropdownOpen: false,
            fieldDisplay: ''
        });
    }

    handleClearField(e) {
        e.preventDefault();
        const rowId = Number(e.currentTarget.dataset.rowId);
        const { options, limitHint } = this.getFieldOptions('');
        this.updateFilterRow(rowId, {
            fieldName: '',
            fieldType: '',
            fieldDisplay: '',
            isDropdownOpen: true,
            fieldOptions: options,
            fieldLimitHint: limitHint,
            noFieldOptions: options.length === 0,
            operator: '',
            value: '',
            multiValues: [],
            operatorOptions: [],
            valueOptions: [],
            isPicklist: false,
            isBoolean: false
        });
    }

    handleSelectField(e) {
        e.preventDefault();
        const rowId = Number(e.currentTarget.dataset.rowId);
        const fieldName = e.currentTarget.dataset.value;
        this.selectFieldByName(rowId, fieldName);
    }

    selectFieldByName(rowId, fieldName) {
        const field = this.filterableFields.find((item) => item.value === fieldName);
        if (!field) return;
        const type = field.dataType;
        const textTypes = ['STRING', 'TEXTAREA', 'EMAIL', 'PHONE', 'URL', 'PICKLIST', 'COMBOBOX'];
        const comparableTypes = ['DOUBLE', 'CURRENCY', 'PERCENT', 'INTEGER', 'LONG', 'DATE', 'DATETIME'];
        const isBoolean = type === 'BOOLEAN';
        const isPicklist = type === 'PICKLIST';
        const baseInputType = {
            DATE: 'date',
            DATETIME: 'datetime',
            DOUBLE: 'number',
            CURRENCY: 'number',
            PERCENT: 'number',
            INTEGER: 'number',
            LONG: 'number'
        }[type] || 'text';
        let valueOptions = isPicklist ? (field.picklistValues || []) : [];
        if (isBoolean) {
            valueOptions = [
                { label: 'True', value: 'true' },
                { label: 'False', value: 'false' }
            ];
        }
        const operatorOptions = isBoolean
            ? OPERATOR_OPTIONS.boolean
            : textTypes.includes(type)
                ? OPERATOR_OPTIONS.text
                : comparableTypes.includes(type)
                    ? OPERATOR_OPTIONS.comparable
                    : OPERATOR_OPTIONS.simple;
        this.updateFilterRow(rowId, {
            fieldName,
            fieldType: type,
            fieldDisplay: field.label,
            isDropdownOpen: false,
            operator: 'equals',
            value: '',
            multiValues: [],
            operatorOptions,
            valueOptions,
            baseInputType,
            isPicklist,
            isBoolean
        });
    }

    handleFilterOperatorChange(e) {
        const rowId = Number(e.currentTarget.dataset.rowId);
        const operator = e.detail.value;
        this.updateFilterRow(rowId, { operator, value: '', multiValues: [] });
    }

    handleFilterValueChange(e) {
        this.updateFilterRow(Number(e.currentTarget.dataset.rowId), { value: e.detail.value });
    }

    handleMultiValueChange(e) {
        const selected = e.detail.value || [];
        this.updateFilterRow(Number(e.currentTarget.dataset.rowId), {
            multiValues: selected,
            value: selected.join(',')
        });
    }

    handleRemoveFilter(e) {
        const rowId = Number(e.currentTarget.dataset.rowId);
        this.filterRows = this.filterRows
            .filter((row) => row.id !== rowId)
            .map((row, idx) => this.decorateRow(row, idx));
        if (this.filterRows.length <= 1) {
            this.logicMode = 'AND';
            this.customLogic = '';
        }
    }

    async handleCalculate() {
        if ((this.fromDate && !this.toDate) || (!this.fromDate && this.toDate)) {
            this.toast('Incomplete dates', 'Select both From and To dates, or leave both blank.', 'error');
            return;
        }
        const filtersJson = this.serializeFilters();
        if (filtersJson === null) return;
        this.isBusy = true;
        try {
            this.archiveRequest = {
                objectName: this.selectedObject,
                fromDate: this.fromDate || null,
                toDate: this.toDate || null,
                filtersJson
            };
            this.estimate = await getEstimate(this.archiveRequest);
            if (this.estimate.recordCount === 0) {
                this.toast('Nothing to archive', 'No records matched the selected criteria.', 'info');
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

    openResetModal() {
        this.modalMode = 'reset';
        this.showModal = true;
    }

    openRestoreModal() {
        this.modalMode = 'restore';
        this.showModal = true;
    }

    async openCleanupModal() {
        this.cleanupDays = DEFAULT_CLEANUP_DAYS;
        this.modalMode = 'cleanup';
        this.cleanupResult = null;
        this.showModal = true;
        await this.runCleanupDryRun();
    }

    async handleDaysChange(e) {
        this.cleanupDays = parseInt(e.target.value, 10);
        await this.runCleanupDryRun();
    }

    async runCleanupDryRun() {
        this.isBusy = true;
        try {
            this.cleanupResult = await cleanupDryRunJob({ jobId: this.job.Id, days: this.cleanupDays });
        } catch (e) {
            this.cleanupResult = null;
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
                const jobId = await startArchive(this.archiveRequest);
                this.toast('Started', 'Record selection and archive job started.', 'success');
                this.showModal = false;
                await this.trackJob(jobId);
            } else if (this.isRestoreModal) {
                await startRestore({ jobId: this.job.Id });
                this.toast('Restore started', 'Your archived records are being restored.', 'success');
                this.showModal = false;
                await this.trackJob(this.job.Id);
            } else if (this.isCleanupModal) {
                await startCleanup({ jobId: this.job.Id, days: this.cleanupDays });
                this.toast('Started', 'Archive cleanup started.', 'success');
                this.showModal = false;
                await this.trackJob(this.job.Id);
            } else if (this.isResetModal) {
                this.job = await resetStuckJob({ jobId: this.job.Id });
                this.stopPolling();
                this.toast('Job reset', `Job ${this.job.Name} was reset to ${this.job.Status__c}.`, 'success');
                this.showModal = false;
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
            const recent = await getRecentJobs();
            this.jobs = (recent || []).map((j) => ({ ...j, recordUrl: `/${j.Id}` }));
        } catch (e) {
            this.toast('Error', this.msg(e), 'error');
        }
    }

    async trackJob(jobId) {
        this.trackedJobId = jobId;
        this.stopPolling();
        await this.refreshJob(jobId);
        if (this.trackedJobId === jobId && this.job && ACTIVE.includes(this.job.Status__c)) {
            this.pollHandle = setInterval(() => this.refreshJob(jobId), POLL_MS);
        }
    }

    async refreshJob(jobId) {
        if (this.isRefreshing) {
            return;
        }
        this.isRefreshing = true;
        try {
            const loadedJob = await getJob({ jobId });
            if (this.trackedJobId !== jobId) {
                return;
            }
            const f = await getBackupFiles({ jobId });
            if (this.trackedJobId !== jobId) {
                return;
            }
            this.job = loadedJob;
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
        } finally {
            this.isRefreshing = false;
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

    decorateRow(row, index) {
        const isMultiOp = row.operator === 'in' || row.operator === 'notIn';
        const showValue = Boolean(row.operator) && row.operator !== 'isNull' && row.operator !== 'isNotNull';
        const isMultiPicklistInput = showValue && row.isPicklist && isMultiOp;
        const isSinglePicklistInput = showValue && row.isPicklist && !isMultiOp;
        const isStandardInput = showValue && !row.isPicklist && !row.isBoolean;
        const inputType = isMultiOp ? 'text' : (row.baseInputType || 'text');
        const valueLabel = isMultiOp ? 'Values (comma-separated)' : 'Value';
        const valuePlaceholder = isMultiOp ? 'e.g. United, United Kingdom' : '';
        const comboboxClass = `slds-combobox slds-dropdown-trigger slds-dropdown-trigger_click${row.isDropdownOpen ? ' slds-is-open' : ''}`;
        return {
            ...row,
            indexLabel: `#${index + 1}`,
            comboboxClass,
            showValue,
            isMultiPicklistInput,
            isSinglePicklistInput,
            isStandardInput,
            inputType,
            valueLabel,
            valuePlaceholder
        };
    }

    updateFilterRow(rowId, updates) {
        this.filterRows = this.filterRows.map((row, idx) =>
            row.id === rowId ? this.decorateRow({ ...row, ...updates }, idx) : this.decorateRow(row, idx)
        );
    }

    getFieldOptions(searchText) {
        const query = (searchText || '').trim().toLowerCase();
        let matched;
        if (!query) {
            matched = this.filterableFields;
        } else {
            const startsWithMatches = [];
            const containsMatches = [];
            for (const field of this.filterableFields) {
                const labelLower = field.label.toLowerCase();
                const valueLower = field.value.toLowerCase();
                if (labelLower.startsWith(query) || valueLower.startsWith(query)) {
                    startsWithMatches.push(field);
                } else if (labelLower.includes(query) || valueLower.includes(query)) {
                    containsMatches.push(field);
                }
            }
            matched = [...startsWithMatches, ...containsMatches];
        }
        const totalMatches = matched.length;
        const options = matched
            .slice(0, FIELD_OPTIONS_LIMIT)
            .map((field) => ({ label: field.label, value: field.value }));
        const limitHint = totalMatches > FIELD_OPTIONS_LIMIT
            ? `Showing ${FIELD_OPTIONS_LIMIT} of ${totalMatches} fields — type to narrow`
            : '';
        return { options, limitHint };
    }

    serializeFilters() {
        const conditions = [];
        for (const row of this.filterRows) {
            if (!row.fieldName || !row.operator) {
                this.toast('Incomplete filter', 'Select a field and operator for each filter row.', 'error');
                return null;
            }
            if (row.showValue && (row.value === '' || row.value === null || row.value === undefined)) {
                this.toast('Missing filter value', `Enter a value for ${row.fieldName}.`, 'error');
                return null;
            }
            const cond = {
                fieldName: row.fieldName,
                operator: row.operator,
                value: row.value
            };
            if (row.isMultiPicklistInput && Array.isArray(row.multiValues) && row.multiValues.length > 0) {
                cond.values = row.multiValues;
                cond.value = row.multiValues.join(', ');
            }
            conditions.push(cond);
        }
        let logic = 'AND';
        if (conditions.length > 1) {
            if (this.logicMode === 'CUSTOM') {
                if (!this.customLogic || !this.customLogic.trim()) {
                    this.toast('Missing custom logic', 'Enter custom filter logic, e.g. (1 OR 2) AND 3.', 'error');
                    return null;
                }
                logic = this.customLogic.trim();
            } else {
                logic = this.logicMode;
            }
        }
        return JSON.stringify({ conditions, logic });
    }

    formatFilterSummary(filtersJson) {
        if (!filtersJson) return '';
        try {
            const cfg = JSON.parse(filtersJson);
            if (!cfg || !Array.isArray(cfg.conditions) || cfg.conditions.length === 0) {
                return '';
            }
            const parts = cfg.conditions.map((c, idx) => {
                const op = OPERATOR_LABELS[c.operator] || c.operator;
                const displayVal = Array.isArray(c.values) && c.values.length ? c.values.join(', ') : c.value;
                const val = c.operator === 'isNull' || c.operator === 'isNotNull' ? '' : ` "${displayVal}"`;
                return `${idx + 1}. ${c.fieldName} ${op}${val}`;
            });
            const logicLabel = cfg.conditions.length > 1 ? ` [${cfg.logic || 'AND'}]` : '';
            return `${parts.join('  |  ')}${logicLabel}`;
        } catch (e) {
            return '';
        }
    }
}
