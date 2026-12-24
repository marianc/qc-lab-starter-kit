import React, { useEffect, useState, useMemo } from 'react';
import { useAuthStore } from '@/store/authStore';
import { 
  DetailView, 
  DetailViewHeader, 
  DetailViewContent, 
  DetailContainer, 
  DetailColumn, 
  DetailItem 
} from '@/components/common/ui';
import MeasurementEditDialog from './MeasurementEditDialog';
import ConfirmationDialog from '@/components/common/ConfirmationDialog';
import ArrayItemDialog from '@/components/common/ArrayItemDialog';
import SelectDialog from '@/components/common/SelectDialog';
import SelectSopVersionsDialog, { type SopVersionSelectItem } from './SelectSopVersionsDialog';
import SelectReagentLotsDialog from './SelectReagentLotsDialog';
import SelectCrmDialog from './SelectCrmDialog';
import type { TestDto, FormParamValueEnumDto, TestEquipmentDto } from '@/types/test';
import { isArrayTest, getTestTypeId, getTestUnitName, getTestEnums, formatTestDisplayName, formatTestLabelWithUnit, formatTestNameWithUnit } from '@/types/test';
import type { MeasurementSopVersionDto, SopDto } from '@/types/sop';
import type { EquipmentDto } from '@/types/equipment';
import type { FormDto, FormParamValueDto } from '@/types/form';
import type { ReceptionDetailDto } from '@/types/reception';
import type { MeasurementParamDetailDto, MeasurementReagentLotDto, MeasurementApplicableReagentLotDto, CrmValueItemDto, CrmSelectionDto } from '@/types/measurement';
import measurementsService from '@/services/measurementsService';
import testsService from '@/services/testsService';
import formsService from '@/services/formsService';
import equipmentsService from '@/services/equipmentsService';
import reagentsService from '@/services/reagentsService';
import CertificateDetailView from '@/components/certificates/CertificateDetailView';
import SupplierLotDetailView from '@/components/reagents/SupplierLotDetailView';
import { formatDate, getEnumItems, cleanNumeric } from '@/lib/utils';
import styles from './TestFormDetailView.module.css';

interface Props {
  measurementId: number;
  formId: number;
  receptionId: number;
  onClose: () => void;
  breadcrumbs: string[];
  allTests: TestDto[];
  allForms: FormDto[];
  reception: ReceptionDetailDto;
}

const TestFormDetailView: React.FC<Props> = ({ 
  measurementId, 
  formId, 
  receptionId,
  onClose, 
  breadcrumbs, 
  allTests, 
  allForms,
  reception
}) => {
  const { user: currentUser } = useAuthStore();
  const [measurement, setMeasurement] = useState<MeasurementParamDetailDto | null>(null);
  const [formData, setFormData] = useState<Record<string, any>>({});
  const [formParamValues, setFormParamValues] = useState<FormParamValueDto[]>([]);
  const [formName, setFormName] = useState('');
  const [allFormParamValueEnums, setAllFormParamValueEnums] = useState<FormParamValueEnumDto[]>([]);
  const [associatedEquipments, setAssociatedEquipments] = useState<TestEquipmentDto[]>([]);
  const [associatedSopVersions, setAssociatedSopVersions] = useState<MeasurementSopVersionDto[]>([]);
  const [associatedReagentLots, setAssociatedReagentLots] = useState<MeasurementReagentLotDto[]>([]);
  const [allEquipments, setAllEquipments] = useState<EquipmentDto[]>([]);
  
  const [selectedCertificateId, setSelectedCertificateId] = useState<number | null>(null);
  const [selectedSupplierLot, setSelectedSupplierLot] = useState<{ controlCodeId: number; reagentId: number } | null>(null);
  
  const [showCommentDialog, setShowCommentDialog] = useState(false);
  const [showDeleteConfirmation, setShowDeleteConfirmation] = useState(false);
  const [showArrayItemDialog, setShowArrayItemDialog] = useState(false);
  const [showEquipmentDialog, setShowEquipmentDialog] = useState(false);
  const [showSopVersionsDialog, setShowSopVersionsDialog] = useState(false);
  const [showReagentLotsDialog, setShowReagentLotsDialog] = useState(false);
  const [applicableSopVersions, setApplicableSopVersions] = useState<SopVersionSelectItem[]>([]);
  const [applicableReagentLots, setApplicableReagentLots] = useState<MeasurementApplicableReagentLotDto[]>([]);
  
  const [groupedParamsForDialog, setGroupedParamsForDialog] = useState<FormParamValueDto[]>([]);
  const [editingArrayIndex, setEditingArrayIndex] = useState<number>(-1);
  const [initialArrayItemValue, setInitialArrayItemValue] = useState<Record<string, any>>({});
  
  const [crmSelections, setCrmSelections] = useState<Record<string, CrmSelectionDto>>({});
  const [showCrmDialog, setShowCrmDialog] = useState(false);
  const [activeCrmParams, setActiveCrmParams] = useState<FormParamValueDto[]>([]);
  const [activeCrmTest, setActiveCrmTest] = useState<TestDto | null>(null);
  const [crmValues, setCrmValues] = useState<CrmValueItemDto[]>([]);
  const [crmLoading, setCrmLoading] = useState(false);

  const openCrmDialog = async (params: FormParamValueDto[], test: TestDto | null) => {
    if (params.length === 0) return;
    const primary = params[0];
    setActiveCrmParams(params);
    setActiveCrmTest(test);
    setShowCrmDialog(true);
    setCrmLoading(true);
    try {
      const requiredIdx =
        test?.structureTypeId === 3
          ? params.map(p => p.keyIdx ?? 0)
          : undefined;
      const values = await testsService.getCertifiedReferenceValues(primary.testId, requiredIdx);
      setCrmValues(values);
    } catch (err) {
      console.error('Failed to load certified reference values:', err);
      setCrmValues([]);
    } finally {
      setCrmLoading(false);
    }
  };

  const handleSelectCrmValue = (item: CrmValueItemDto) => {
    if (activeCrmParams.length === 0) return;
    const primary = activeCrmParams[0];
    const isDict = activeCrmTest?.structureTypeId === 3;

    if (isDict && activeCrmTest) {
      setFormData(prev => {
        const updatedDict: Record<string, unknown> = { ...(prev[primary.code] || {}) };
        activeCrmParams.forEach(p => {
          const keyIdx = p.keyIdx ?? 0;
          const tv = activeCrmTest.testValues?.find(v => v.keyIdx === keyIdx);
          const dictKey = tv?.key || `k${keyIdx}`;
          const rawVal =
            item.values && item.values[String(keyIdx)] !== undefined
              ? item.values[String(keyIdx)]
              : null;
          updatedDict[dictKey] = rawVal;
        });
        return {
          ...prev,
          [primary.code]: updatedDict
        };
      });
    } else {
      const rawVal =
        item.values && item.values['0'] !== undefined
          ? item.values['0']
          : item.value;
      handleFormChange(primary.code, rawVal);
    }

    setCrmSelections(prev => ({
      ...prev,
      [primary.code]: {
        certifiedReferenceCertificateId: item.source === 'Cert' ? (item.certificateId ?? null) : null,
        certifiedReferenceControlCodeId: item.source === 'Supplier' ? (item.controlCodeId ?? null) : null,
        lotCode: item.lotCode,
        source: item.source
      }
    }));
    setShowCrmDialog(false);
  };

  const renderCrmSourceButton = (code: string) => {
    const selection = crmSelections[code];
    if (!selection) return null;
    if (selection.certifiedReferenceCertificateId) {
      return (
        <button
          type="button"
          onClick={() => setSelectedCertificateId(selection.certifiedReferenceCertificateId!)}
          className="action-button secondary small-button"
        >
          Certificate #{selection.certifiedReferenceCertificateId}
        </button>
      );
    }
    if (selection.certifiedReferenceControlCodeId) {
      const lotLabel = selection.lotCode
        ? `Supplier Lot ${selection.lotCode}`
        : `Supplier Lot ${selection.certifiedReferenceControlCodeId}`;
      return (
        <button
          type="button"
          onClick={async () => {
            try {
              const lot = await reagentsService.getReagentLot(selection.certifiedReferenceControlCodeId!);
              setSelectedSupplierLot({ controlCodeId: lot.controlCodeId, reagentId: lot.materialId });
            } catch (err) {
              console.error('Failed to fetch supplier lot for CRM detail view', err);
            }
          }}
          className="action-button secondary small-button"
        >
          {lotLabel}
        </button>
      );
    }
    return null;
  };

  useEffect(() => {
    loadInitialData();
    equipmentsService.getAllEquipments().then(setAllEquipments);
  }, [measurementId, formId]);

  const loadInitialData = async () => {
    const f = allForms.find(form => form.id === formId);
    if (!f) return;

    setFormName(f.name);
    
    const rawParams = await formsService.getFormParamValues(formId);
    const params: FormParamValueDto[] = rawParams
      .filter(p => !p.isCalculated)
      .sort((a, b) => a.nrOrd - b.nrOrd);

    setFormParamValues(params);

    const enumParamTestIds = params.filter(p => p.typeId === 4).map(p => p.testId);
    const enums = allTests
      .filter(t => enumParamTestIds.includes(t.id) && getTestEnums(t))
      .flatMap(t => getEnumItems(getTestEnums(t)!).map(e => ({ ...e, testId: t.id })));
    setAllFormParamValueEnums(enums);

    if (measurementId === 0) {
      setMeasurement({
        id: 0,
        receptionId: receptionId,
        formId: formId,
        isReported: false,
        useDefaultEquipment: true,
        isReadonly: false,
        userUpdatedId: currentUser?.id || 0,
        userUpdatedTag: currentUser?.name || '',
        userReportedTag: null,
        dateUpdated: new Date().toISOString(),
        comments: null,
        measurementData: {},
        calculatedResults: {},
        conditionPass: {},
        crmSelections: {}
      });
      const initialData: Record<string, any> = {};
      params.forEach(p => {
        const test = allTests.find(t => t.id === p.testId);
        if (p.structureTypeId === 2) {
          initialData[p.code] = [];
        } else if (test?.structureTypeId === 3) {
          if (!initialData[p.code]) initialData[p.code] = {};
          const tv = test.testValues?.find(v => v.keyIdx === p.keyIdx);
          const dictKey = tv?.key || `k${p.keyIdx}`;
          initialData[p.code][dictKey] = null;
        } else {
          initialData[p.code] = null;
        }
      });
      setFormData(initialData);
      setAssociatedEquipments([]);
    } else {
      try {
        const data = await measurementsService.getMeasurementParam(measurementId);
        setMeasurement(data);
        setCrmSelections(data.crmSelections || {});
        const combinedData = { ...data.measurementData, ...data.calculatedResults };
        
        // Ensure all array and dict params have correct initial structure with all keys populated
        params.forEach(p => {
          const test = allTests.find(t => t.id === p.testId);
          if (p.structureTypeId === 2 && (!combinedData[p.code] || !Array.isArray(combinedData[p.code]))) {
            combinedData[p.code] = [];
          } else if (test?.structureTypeId === 3) {
            if (!combinedData[p.code] || typeof combinedData[p.code] !== 'object') {
              combinedData[p.code] = {};
            }
            const tv = test.testValues?.find(v => v.keyIdx === p.keyIdx);
            const dictKey = tv?.key || `k${p.keyIdx}`;
            if (combinedData[p.code][dictKey] === undefined) {
              combinedData[p.code][dictKey] = null;
            }
          }
        });
        setFormData(combinedData);

        const equipments = await measurementsService.getMeasurementEquipments(measurementId);
        setAssociatedEquipments(equipments);

        const sops = await measurementsService.getMeasurementSopVersions(measurementId);
        setAssociatedSopVersions(sops);

        const reagentLots = await measurementsService.getMeasurementReagentLots(measurementId);
        setAssociatedReagentLots(reagentLots);

        const applicableSops = await measurementsService.getMeasurementApplicableSopVersions(measurementId);
        const selectableItems: SopVersionSelectItem[] = applicableSops.map((sop: MeasurementSopVersionDto) => ({
          id: sop.id,
          sopId: sop.sopId,
          docCode: sop.docCode,
          title: sop.title,
          versionNumber: sop.versionNumber,
          isActive: sop.isActive,
          name: `${sop.docCode} (v${sop.versionNumber}) - ${sop.title}`
        }));
        setApplicableSopVersions(selectableItems);

        const applicableReagents = await measurementsService.getMeasurementApplicableReagentLots(measurementId);
        setApplicableReagentLots(applicableReagents);
      } catch (err) {
        console.error('Failed to fetch measurement param:', err);
      }
    }
  };

  const handleEquipmentSelectionSave = async (selectedIds: number[]) => {
    try {
      if (measurement && measurement.id > 0) {
        await measurementsService.updateMeasurementEquipments(measurement.id, { equipmentIds: selectedIds });
        const equipments = await measurementsService.getMeasurementEquipments(measurement.id);
        setAssociatedEquipments(equipments);
      }
      setShowEquipmentDialog(false);
    } catch (err) {
      console.error('Failed to update measurement equipments', err);
    }
  };

  const handleSopVersionsSelectionSave = async (selectedIds: number[]) => {
    try {
      if (measurement && measurement.id > 0) {
        await measurementsService.updateMeasurementSopVersions(measurement.id, { sopVersionIds: selectedIds });
        const sops = await measurementsService.getMeasurementSopVersions(measurement.id);
        setAssociatedSopVersions(sops);
      }
      setShowSopVersionsDialog(false);
    } catch (err) {
      console.error('Failed to update measurement SOP versions', err);
    }
  };

  const handleReagentLotsSelectionSave = async (selectedIds: number[]) => {
    try {
      if (measurement && measurement.id > 0) {
        await measurementsService.updateMeasurementReagentLots(measurement.id, { controlCodeIds: selectedIds });
        setShowReagentLotsDialog(false);
        const reagentLots = await measurementsService.getMeasurementReagentLots(measurement.id);
        setAssociatedReagentLots(reagentLots);
        const applicableReagents = await measurementsService.getMeasurementApplicableReagentLots(measurement.id);
        setApplicableReagentLots(applicableReagents);
      }
    } catch (err) {
      console.error('Failed to update measurement reagent lots', err);
    }
  };

  const nonArrayParams = useMemo(() => formParamValues.filter(p => p.structureTypeId !== 2), [formParamValues]);
  const nonArrayEntries = useMemo(() => {
    type Entry =
      | { kind: 'single'; param: FormParamValueDto; test: TestDto | null }
      | { kind: 'dictionary'; testId: number; code: string; test: TestDto; params: FormParamValueDto[] };

    const entries: Entry[] = [];
    const dictMap = new Map<string, { kind: 'dictionary'; testId: number; code: string; test: TestDto; params: FormParamValueDto[] }>();

    nonArrayParams.forEach(param => {
      const test = allTests.find(t => t.id === param.testId) ?? null;
      if (test && test.structureTypeId === 3) {
        const groupKey = `${param.testId}:${param.code}`;
        const existing = dictMap.get(groupKey);
        if (existing) {
          existing.params.push(param);
        } else {
          const group: { kind: 'dictionary'; testId: number; code: string; test: TestDto; params: FormParamValueDto[] } = {
            kind: 'dictionary',
            testId: param.testId,
            code: param.code,
            test,
            params: [param]
          };
          dictMap.set(groupKey, group);
          entries.push(group);
        }
      } else {
        entries.push({ kind: 'single', param, test });
      }
    });

    return entries;
  }, [nonArrayParams, allTests]);
  const standaloneArrayParams = useMemo(() => formParamValues.filter(p => p.structureTypeId === 2 && !p.codeRelatedArrays), [formParamValues]);
  const groupedArrayParams = useMemo(() => {
    const groups: Record<string, FormParamValueDto[]> = {};
    formParamValues.filter(p => p.structureTypeId === 2 && p.codeRelatedArrays).forEach(p => {
      const key = p.codeRelatedArrays!;
      if (!groups[key]) groups[key] = [];
      groups[key].push(p);
    });
    return groups;
  }, [formParamValues]);

  const handleFormChange = (code: string, val: any) => {
    setFormData(prev => ({ ...prev, [code]: val }));
  };

  const handleSaveMeasurement = (comment: string, useDefaultEquipment: boolean) => {
    if (measurement) {
      setMeasurement({ ...measurement, comments: comment, useDefaultEquipment: useDefaultEquipment });
    }
    setShowCommentDialog(false);
  };

  const saveChanges = async () => {
    if (!measurement || !currentUser) return;

    try {
      let finalId = measurement.id;
      if (finalId === 0) {
        const res = await measurementsService.createMeasurement({
          receptionId: measurement.receptionId,
          formId: measurement.formId,
          comments: measurement.comments || null,
          isReported: measurement.isReported
        });
        finalId = res.id;
      }

      // Filter out calculated fields - formParamValues only contains non-calculated ones
      const dataToSave: Record<string, any> = {};
      formParamValues.forEach(p => {
        const test = allTests.find(t => t.id === p.testId);
        if (test?.structureTypeId === 3) {
          if (!dataToSave[p.code]) {
            dataToSave[p.code] = {};
          }
          const valObj = formData[p.code] || {};
          const tv = test.testValues?.find(v => v.keyIdx === p.keyIdx);
          const dictKey = tv?.key || `k${p.keyIdx}`;
          if (valObj[dictKey] !== undefined) {
            dataToSave[p.code][dictKey] = cleanNumeric(valObj[dictKey]);
          }
        } else if (p.structureTypeId === 2) {
          dataToSave[p.code] = cleanNumeric(formData[p.code] || []);
        } else {
          dataToSave[p.code] = cleanNumeric(formData[p.code]);
        }
      });

      await measurementsService.updateMeasurementParam(finalId, {
        comments: measurement.comments || null,
        useDefaultEquipment: measurement.useDefaultEquipment,
        isReported: measurement.isReported,
        measurementData: dataToSave,
        crmSelections: crmSelections
      });
      onClose();
    } catch (err) {
      console.error('Failed to save changes:', err);
    }
  };

  const cleanNumericData = (val: any, structureTypeId: number) => {
    if (structureTypeId === 2) {
      if (Array.isArray(val)) {
        return val.map(item => toDouble(item));
      }
      return val !== null && val !== undefined ? [toDouble(val)] : [];
    }
    if (structureTypeId === 3) {
      if (val && typeof val === 'object') {
        const cleaned: Record<string, any> = {};
        Object.entries(val).forEach(([k, v]) => {
          cleaned[k] = toDouble(v);
        });
        return cleaned;
      }
      return val;
    }
    return toDouble(val);
  };

  const toDouble = (val: any) => {
    if (val === null || val === undefined || val === '') return null;
    const num = parseFloat(val);
    return isNaN(num) ? val : num;
  };

  const handleDeleteConfirm = async () => {
    if (!measurement) return;
    try {
      await measurementsService.deleteMeasurement(measurement.id);
      onClose();
    } catch (err) {
      console.error('Failed to delete measurement:', err);
    }
  };

  const getParamEnums = (param: FormParamValueDto) => {
    const test = allTests.find(t => t.id === param.testId);
    const tv = test?.testValues?.find(v => v.keyIdx === (param.keyIdx ?? 0)) || test?.testValues?.[param.keyIdx ?? 0] || test?.testValues?.[0];
    return getEnumItems(tv?.enums);
  };

  const getDisplayValue = (param: FormParamValueDto, val: any) => {
    const test = allTests.find(t => t.id === param.testId);
    const isDict = test?.structureTypeId === 3;
    const tv = isDict ? test.testValues?.find(v => v.keyIdx === param.keyIdx) : null;
    const dictKey = tv?.key || (isDict ? `k${param.keyIdx}` : null);
    
    const actualVal = isDict 
      ? (val && typeof val === 'object' ? val[dictKey!] : null)
      : val;

    if (actualVal === null || actualVal === undefined || actualVal === '') return '-';
    if (param.typeId === 3) return actualVal === 1 || actualVal === true || actualVal.toString() === '1' ? 'Yes' : 'No';
    if (param.typeId === 4) {
      const enums = getParamEnums(param);
      return enums.find(e => e.value.toString() === actualVal.toString())?.name || actualVal.toString();
    }
    return actualVal.toString();
  };

  const renderControl = (param: FormParamValueDto, disabled: boolean = false) => {
    const test = allTests.find(t => t.id === param.testId);
    const isDict = test?.structureTypeId === 3;
    const tv = isDict ? test.testValues?.find(v => v.keyIdx === param.keyIdx) : null;
    const dictKey = tv?.key || (isDict ? `k${param.keyIdx}` : null);

    const value = isDict 
      ? (formData[param.code] || {})[dictKey!] ?? ''
      : formData[param.code] ?? '';

    const typeId = isDict ? (tv?.typeId ?? param.typeId) : param.typeId;

    const onChange = (e: React.ChangeEvent<any>) => {
      let val = e.target.value;
      if (typeId === 1 || typeId === 2) {
        val = val === '' ? null : parseFloat(val);
      }
      if (isDict) {
        setFormData(prev => ({
          ...prev,
          [param.code]: {
            ...(prev[param.code] || {}),
            [dictKey!]: val
          }
        }));
      } else {
        handleFormChange(param.code, val);
      }
    };

    switch (typeId) {
      case 1: // Integer
        return <input type="number" step="1" value={value ?? ''} onChange={onChange} disabled={disabled} className="form-control" />;
      case 2: // Real
        return <input type="number" step="any" value={value ?? ''} onChange={onChange} disabled={disabled} className="form-control" />;
      case 3: // Boolean
        return (
          <select value={value ?? ''} onChange={onChange} disabled={disabled} className="form-control">
            <option value="">-- No Selection --</option>
            <option value="1">Yes</option>
            <option value="0">No</option>
          </select>
        );
      case 4: // Enum
        return (
          <select value={value ?? ''} onChange={onChange} disabled={disabled} className="form-control">
            <option value="">-- Select --</option>
            {getParamEnums(param).map(enumItem => (
              <option key={enumItem.value} value={enumItem.value}>{enumItem.name}</option>
            ))}
          </select>
        );
      default:
        return <input type="text" value={value ?? ''} onChange={onChange} disabled={disabled} className="form-control" />;
    }
  };

  const openArrayItemDialog = (param: FormParamValueDto) => {
    setEditingArrayIndex(-1);
    setInitialArrayItemValue({});
    if (param.codeRelatedArrays) {
      setGroupedParamsForDialog(formParamValues.filter(p => p.structureTypeId === 2 && p.codeRelatedArrays === param.codeRelatedArrays));
    } else {
      setGroupedParamsForDialog([param]);
    }
    setShowArrayItemDialog(true);
  };

  const editArrayItem = (param: FormParamValueDto, idx: number) => {
    setEditingArrayIndex(idx);
    const group = param.codeRelatedArrays 
      ? formParamValues.filter(p => p.structureTypeId === 2 && p.codeRelatedArrays === param.codeRelatedArrays)
      : [param];
    
    setGroupedParamsForDialog(group);
    const vals: Record<string, any> = {};
    group.forEach(p => {
      vals[p.code] = formData[p.code][idx];
    });
    setInitialArrayItemValue(vals);
    setShowArrayItemDialog(true);
  };

  const handleArrayItemSave = (itemValues: Record<string, any>) => {
    const newFormData = { ...formData };
    groupedParamsForDialog.forEach(p => {
      const list = [...(newFormData[p.code] || [])];
      if (editingArrayIndex === -1) {
        list.push(itemValues[p.code]);
      } else {
        list[editingArrayIndex] = itemValues[p.code];
      }
      newFormData[p.code] = list;
    });
    setFormData(newFormData);
    setShowArrayItemDialog(false);
  };

  const deleteArrayItem = (param: FormParamValueDto, idx: number) => {
    const newFormData = { ...formData };
    const group = param.codeRelatedArrays 
      ? formParamValues.filter(p => p.structureTypeId === 2 && p.codeRelatedArrays === param.codeRelatedArrays)
      : [param];
    
    group.forEach(p => {
      const list = [...(newFormData[p.code] || [])];
      list.splice(idx, 1);
      newFormData[p.code] = list;
    });
    setFormData(newFormData);
  };

  if (!measurement) return <div>Loading measurement details...</div>;

  return (
    <DetailView>
      <DetailViewHeader title={`Testing Form: ${formName}`} onBack={onClose} breadcrumbs={breadcrumbs} />
      <DetailViewContent>
        <div className="testing-form-generic">
          <DetailContainer>
            <DetailColumn>
              <DetailItem label="Measurement ID" value={measurement.id.toString()} />
              <DetailItem label="Comments" value={measurement.comments || "-"} />
              <DetailItem label="Use Default Equipment" value={measurement.useDefaultEquipment ? "Yes" : "No"} />
              {!measurement.isReadonly && (
                <div className="comment-actions">
                  <button onClick={() => setShowCommentDialog(true)} className="action-button primary">Edit</button>
                </div>
              )}
            </DetailColumn>
            <DetailColumn>
              {measurement.userUpdatedTag && (
                <DetailItem label="Last Updated By" value={measurement.userUpdatedTag} />
              )}
              <DetailItem label="Last Updated Date" value={formatDate(measurement.dateUpdated || '')} />
              <DetailItem label="Is Reported" value={measurement.isReported ? "Yes" : "No"} />
              {measurement.isReported && measurement.userReportedTag && (
                <DetailItem label="User Reported" value={measurement.userReportedTag} />
              )}
            </DetailColumn>
          </DetailContainer>

          <h2>Form Data</h2>
          {nonArrayEntries.map(entry => {
            if (entry.kind === 'dictionary') {
              const isCrm = entry.test.forCertifiedReference;
              return (
                <div key={`dict-${entry.testId}-${entry.code}`} className={styles.dictionaryGroup}>
                  <div className={styles.dictionaryGroupHeader}>
                    <h3 className={styles.dictionaryGroupTitle}>{entry.test.name}</h3>
                    {isCrm && (
                      measurement.isReadonly ? (
                        renderCrmSourceButton(entry.code)
                      ) : (
                        <button
                          type="button"
                          onClick={() => openCrmDialog(entry.params, entry.test)}
                          className="action-button secondary"
                        >
                          Get Value
                        </button>
                      )
                    )}
                  </div>
                  <div className={styles.dictionaryGroupItems}>
                    {entry.params.map(param => (
                      <div key={`${param.testId}-${param.keyIdx ?? 0}`} className="form-group">
                        <label htmlFor={`${param.code}-${param.keyIdx ?? 0}`}>
                          {formatTestLabelWithUnit(entry.test, param.keyIdx ?? 0, param.name, param.unitName)}
                        </label>
                        {measurement.isReadonly ? (
                          <p className={styles.readonlyValue}>{getDisplayValue(param, formData[param.code])}</p>
                        ) : (
                          renderControl(param, Boolean(isCrm))
                        )}
                      </div>
                    ))}
                  </div>
                </div>
              );
            }

            const { param, test } = entry;
            const isCrm = test?.forCertifiedReference;
            return (
              <div key={`${param.testId}-${param.keyIdx ?? 0}`} className="form-group">
                <label htmlFor={param.code}>
                  {formatTestLabelWithUnit(test, param.keyIdx ?? 0, param.name, param.unitName)}
                </label>
                {measurement.isReadonly ? (
                  <div className={styles.readonlyRow}>
                    <p className={styles.readonlyValue}>{getDisplayValue(param, formData[param.code])}</p>
                    {isCrm && renderCrmSourceButton(param.code)}
                  </div>
                ) : (
                  <div className={styles.crmRow}>
                    <div className={styles.crmInputWrap}>
                      {renderControl(param, Boolean(isCrm))}
                    </div>
                    {isCrm && (
                      <button
                        type="button"
                        onClick={() => openCrmDialog([param], test)}
                        className="action-button secondary"
                      >
                        Get Value
                      </button>
                    )}
                  </div>
                )}
              </div>
            );
          })}

          {standaloneArrayParams.map(param => {
            const test = allTests.find(t => t.id === param.testId);
            return (
              <div key={param.testId} className="form-group">
                <p>Array parameter: {formatTestNameWithUnit(test, param.keyIdx ?? 0, param.name)}</p>
              {!measurement.isReadonly && (
                <button type="button" onClick={() => openArrayItemDialog(param)} className="action-button primary small-button">+</button>
              )}
              <table className="data-table">
                <tbody>
                  {(formData[param.code] || []).map((val: any, idx: number) => (
                    <tr key={idx}>
                      <td>{getDisplayValue(param, val)}</td>
                      {!measurement.isReadonly && (
                        <td>
                          <button type="button" onClick={() => editArrayItem(param, idx)} className="action-button edit-button small-button">Edit</button>
                          <button type="button" onClick={() => deleteArrayItem(param, idx)} className="action-button delete-button small-button">Delete</button>
                        </td>
                      )}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            );
          })}

          {Object.entries(groupedArrayParams).map(([groupKey, group]) => (
            <div key={groupKey} className="form-group">
              <p>Array parameter group: {groupKey}</p>
              {!measurement.isReadonly && (
                <button type="button" onClick={() => openArrayItemDialog(group[0])} className="action-button primary small-button">+</button>
              )}
              <table className="data-table">
                <thead>
                  <tr>
                    {group.map(p => {
                      const test = allTests.find(t => t.id === p.testId);
                      return <th key={p.testId}>{formatTestNameWithUnit(test, p.keyIdx ?? 0, p.name)}</th>;
                    })}
                    {!measurement.isReadonly && <th>Actions</th>}
                  </tr>
                </thead>
                <tbody>
                  {(formData[group[0].code] || []).map((_: any, idx: number) => (
                    <tr key={idx}>
                      {group.map(p => (
                        <td key={p.testId}>{getDisplayValue(p, formData[p.code][idx])}</td>
                      ))}
                      {!measurement.isReadonly && (
                        <td>
                          <button type="button" onClick={() => editArrayItem(group[0], idx)} className="action-button edit-button small-button">Edit</button>
                          <button type="button" onClick={() => deleteArrayItem(group[0], idx)} className="action-button delete-button small-button">Delete</button>
                        </td>
                      )}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ))}

          <div className="form-actions-bar">
            {!measurement.isReadonly && (
              <>
                <button onClick={saveChanges} className="action-button primary">Save Changes</button>
                <button onClick={onClose} className="action-button secondary">Cancel</button>
              </>
            )}
            {!measurement.isReported && !measurement.isReadonly && measurement.id > 0 && (
              <button onClick={() => setShowDeleteConfirmation(true)} className="action-button delete-button">Delete</button>
            )}
          </div>

          <h3 className="section-title">Associated Equipments</h3>
          {associatedEquipments.length > 0 ? (
            <ul className="item-list">
              {associatedEquipments.map(eq => (
                <li key={eq.id}>{eq.equipmentCode} - {eq.name} {eq.serialNumber ? `(${eq.serialNumber})` : ''}</li>
              ))}
            </ul>
          ) : (
            <p>No associated equipments</p>
          )}

          {!measurement.isReadonly && measurement.id > 0 && (
            <div className={`manageTestsContainer ${styles.mt1}`}>
              <button type="button" onClick={() => setShowEquipmentDialog(true)} className="action-button secondary">Manage Equipments</button>
            </div>
          )}

          <h3 className={`section-title ${styles.mt15}`}>Associated SOP Versions</h3>
          {associatedSopVersions.length > 0 ? (
            <ul className="item-list">
              {associatedSopVersions.map(sop => (
                <li key={sop.id}>
                  {sop.docCode} (v{sop.versionNumber}) - {sop.title} {sop.externalEdmsId ? `[EDMS: ${sop.externalEdmsId}]` : ''}
                </li>
              ))}
            </ul>
          ) : (
            <p>No associated SOP versions</p>
          )}

          {!measurement.isReadonly && measurement.id > 0 && (
            <div className={`manageTestsContainer ${styles.mt1}`}>
              <button type="button" onClick={() => setShowSopVersionsDialog(true)} className="action-button secondary">Manage SOP Versions</button>
            </div>
          )}

          <h3 className={`section-title ${styles.mt15}`}>Associated Reagent Lots</h3>
          {associatedReagentLots.length > 0 ? (
            <ul className="item-list">
              {associatedReagentLots.map(lot => (
                <li key={lot.controlCodeId}>
                  {lot.materialName} - {lot.controlCode}
                </li>
              ))}
            </ul>
          ) : (
            <p>No associated reagent lots</p>
          )}

          {!measurement.isReadonly && measurement.id > 0 && (
            <div className={`manageTestsContainer ${styles.mt1}`}>
              <button type="button" onClick={() => setShowReagentLotsDialog(true)} className="action-button secondary">Manage Reagent Lots</button>
            </div>
          )}
        </div>

        {showArrayItemDialog && (
          <ArrayItemDialog 
            open={true}
            groupedParams={groupedParamsForDialog}
            initialValues={initialArrayItemValue}
            allFormParamValueEnums={allFormParamValueEnums}
            isEditing={editingArrayIndex !== -1}
            onSave={handleArrayItemSave}
            onClose={() => setShowArrayItemDialog(false)}
          />
        )}

        <SelectCrmDialog
          open={showCrmDialog}
          activeCrmParams={activeCrmParams}
          activeCrmTest={activeCrmTest}
          crmLoading={crmLoading}
          crmValues={crmValues}
          crmSelections={crmSelections}
          onSelect={handleSelectCrmValue}
          onClose={() => setShowCrmDialog(false)}
          getDisplayValue={getDisplayValue}
        />

        {showCommentDialog && (
          <MeasurementEditDialog 
            open={true}
            title="Edit Measurement Details"
            initialComment={measurement.comments || ""}
            initialUseDefaultEquipment={measurement.useDefaultEquipment}
            onClose={() => setShowCommentDialog(false)}
            onSubmit={handleSaveMeasurement}
          />
        )}

        {showEquipmentDialog && (
          <SelectDialog 
            open={true}
            title="Select Equipments"
            items={allEquipments.map(eq => ({ id: eq.id, name: `${eq.equipmentCode} - ${eq.name}` }))}
            selectedIds={associatedEquipments.map(eq => eq.id)}
            onSave={handleEquipmentSelectionSave}
            onClose={() => setShowEquipmentDialog(false)}
            idPrefix="equipment"
          />
        )}

        {showSopVersionsDialog && (
          <SelectSopVersionsDialog
            open={true}
            title="Select SOP Versions"
            items={applicableSopVersions}
            selectedIds={associatedSopVersions.map(sop => sop.id)}
            onSave={handleSopVersionsSelectionSave}
            onClose={() => setShowSopVersionsDialog(false)}
            idPrefix="sop-version"
          />
        )}

        {showReagentLotsDialog && (
          <SelectReagentLotsDialog
            open={true}
            title="Manage Reagent Lots"
            items={applicableReagentLots}
            onSave={handleReagentLotsSelectionSave}
            onClose={() => setShowReagentLotsDialog(false)}
            idPrefix="reagent-lot"
          />
        )}

        <ConfirmationDialog 
          open={showDeleteConfirmation}
          title="Delete Measurement"
          message="Are you sure you want to delete this measurement?"
          onConfirm={handleDeleteConfirm}
          onCancel={() => setShowDeleteConfirmation(false)}
        />

        {selectedCertificateId && (
          <CertificateDetailView
            certificateId={selectedCertificateId}
            onClose={() => setSelectedCertificateId(null)}
            breadcrumbs={[...breadcrumbs, `Certificate #${selectedCertificateId}`]}
            allTests={allTests}
            currentUser={currentUser}
          />
        )}

        {selectedSupplierLot && (
          <SupplierLotDetailView
            controlCodeId={selectedSupplierLot.controlCodeId}
            reagentId={selectedSupplierLot.reagentId}
            onClose={() => setSelectedSupplierLot(null)}
            breadcrumbs={[...breadcrumbs, `Supplier Lot`]}
          />
        )}
      </DetailViewContent>
    </DetailView>
  );
};

export default TestFormDetailView;
