import React, { useEffect, useMemo, useState, useCallback } from 'react';
import { useForm, type Resolver } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { useAuthStore } from '@/store/authStore';
import { DetailView, DetailViewHeader, DetailViewContent } from '@/components/common/ui';
import ArrayItemDialog from '@/components/common/ArrayItemDialog';
import SelectCrmDialog from './SelectCrmDialog';
import type { TestDto, FormParamValueEnumDto } from '@/types/test';
import { getTestEnums, formatTestLabelWithUnit, formatTestNameWithUnit } from '@/types/test';
import type { FormDto, FormParamValueDto } from '@/types/form';
import type { ReceptionDetailDto } from '@/types/reception';
import type {
  MeasurementParamDetailDto,
  CrmValueItemDto,
  CrmSelectionDto
} from '@/types/measurement';
import measurementsService from '@/services/measurementsService';
import testsService from '@/services/testsService';
import formsService from '@/services/formsService';
import { getEnumItems, cleanNumeric } from '@/lib/utils';
import styles from './TestFormEditDetailView.module.css';

export type ScalarParamValue = string | number | null;
export type DictParamValue = Record<string, ScalarParamValue>;
export type ArrayParamValue = ScalarParamValue[];
export type FormParamEntryValue = ScalarParamValue | DictParamValue | ArrayParamValue;

interface FormValues {
  values: Record<string, FormParamEntryValue>;
}

export interface TestFormEditDetailViewProps {
  measurementId: number;
  formId: number;
  receptionId: number;
  onClose: (saved?: boolean) => void;
  breadcrumbs: string[];
  allTests: TestDto[];
  allForms: FormDto[];
  reception: ReceptionDetailDto;
}

const isRecord = (val: unknown): val is Record<string, unknown> =>
  typeof val === 'object' && val !== null && !Array.isArray(val);

const isEmptyValue = (val: unknown): boolean =>
  val === null || val === undefined || val === '';

const toNumericOrNull = (val: unknown): number | null => {
  if (isEmptyValue(val)) return null;
  if (typeof val === 'number') return Number.isNaN(val) ? null : val;
  const parsed = Number(val);
  return Number.isNaN(parsed) ? null : parsed;
};

const TestFormEditDetailView: React.FC<TestFormEditDetailViewProps> = ({
  measurementId,
  formId,
  receptionId,
  onClose,
  breadcrumbs,
  allTests,
  allForms
}) => {
  const { user: currentUser } = useAuthStore();
  const [measurement, setMeasurement] = useState<MeasurementParamDetailDto | null>(null);
  const [formParamValues, setFormParamValues] = useState<FormParamValueDto[]>([]);
  const [formName, setFormName] = useState('');
  const [allFormParamValueEnums, setAllFormParamValueEnums] = useState<FormParamValueEnumDto[]>([]);
  const [loading, setLoading] = useState(true);
  const [isSaving, setIsSaving] = useState(false);
  const [saveError, setSaveError] = useState<string | null>(null);

  const [showArrayItemDialog, setShowArrayItemDialog] = useState(false);
  const [groupedParamsForDialog, setGroupedParamsForDialog] = useState<FormParamValueDto[]>([]);
  const [editingArrayIndex, setEditingArrayIndex] = useState<number>(-1);
  const [initialArrayItemValue, setInitialArrayItemValue] = useState<Record<string, ScalarParamValue>>({});

  const [crmSelections, setCrmSelections] = useState<Record<string, CrmSelectionDto>>({});
  const [showCrmDialog, setShowCrmDialog] = useState(false);
  const [activeCrmParams, setActiveCrmParams] = useState<FormParamValueDto[]>([]);
  const [activeCrmTest, setActiveCrmTest] = useState<TestDto | null>(null);
  const [crmValues, setCrmValues] = useState<CrmValueItemDto[]>([]);
  const [crmLoading, setCrmLoading] = useState(false);

  const validationSchema = useMemo(() => {
    return z
      .object({
        values: z.record(z.string(), z.unknown())
      })
      .superRefine((data, ctx) => {
        for (const p of formParamValues) {
          const test = allTests.find(t => t.id === p.testId);
          const isDict = test?.structureTypeId === 3;
          const isArr = p.structureTypeId === 2;
          const tv = isDict ? test?.testValues?.find(v => v.keyIdx === p.keyIdx) : null;
          const dictKey = tv?.key || (isDict ? `k${p.keyIdx}` : null);
          const typeId = isDict ? (tv?.typeId ?? p.typeId) : p.typeId;

          const rawEntry = data.values[p.code];

          if (isArr) {
            const arr = Array.isArray(rawEntry) ? rawEntry : [];
            if (p.isRequired && arr.length === 0) {
              ctx.addIssue({
                code: z.ZodIssueCode.custom,
                path: ['values', p.code],
                message: `${p.name} requires at least one value.`
              });
            }
            continue;
          }

          if (isDict && dictKey) {
            const dictObj = isRecord(rawEntry) ? rawEntry : {};
            const dictVal = dictObj[dictKey];
            if (p.isRequired && isEmptyValue(dictVal)) {
              ctx.addIssue({
                code: z.ZodIssueCode.custom,
                path: ['values', p.code, dictKey],
                message: 'This field is required.'
              });
              continue;
            }
            if (!isEmptyValue(dictVal) && typeId === 1) {
              const num = Number(dictVal);
              if (!Number.isInteger(num)) {
                ctx.addIssue({
                  code: z.ZodIssueCode.custom,
                  path: ['values', p.code, dictKey],
                  message: 'Must be an integer.'
                });
              }
            } else if (!isEmptyValue(dictVal) && typeId === 2) {
              const num = Number(dictVal);
              if (Number.isNaN(num)) {
                ctx.addIssue({
                  code: z.ZodIssueCode.custom,
                  path: ['values', p.code, dictKey],
                  message: 'Must be a valid number.'
                });
              }
            }
            continue;
          }

          if (p.isRequired && isEmptyValue(rawEntry)) {
            ctx.addIssue({
              code: z.ZodIssueCode.custom,
              path: ['values', p.code],
              message: 'This field is required.'
            });
            continue;
          }

          if (!isEmptyValue(rawEntry) && typeId === 1) {
            const num = Number(rawEntry);
            if (!Number.isInteger(num)) {
              ctx.addIssue({
                code: z.ZodIssueCode.custom,
                path: ['values', p.code],
                message: 'Must be an integer.'
              });
            }
          } else if (!isEmptyValue(rawEntry) && typeId === 2) {
            const num = Number(rawEntry);
            if (Number.isNaN(num)) {
              ctx.addIssue({
                code: z.ZodIssueCode.custom,
                path: ['values', p.code],
                message: 'Must be a valid number.'
              });
            }
          }
        }
      });
  }, [formParamValues, allTests]);

  const {
    watch,
    setValue,
    reset,
    handleSubmit,
    formState: { errors }
  } = useForm<FormValues>({
    resolver: zodResolver(validationSchema) as unknown as Resolver<FormValues>,
    defaultValues: { values: {} }
  });

  const watchedValues = watch('values');

  const loadInitialData = useCallback(async () => {
    setLoading(true);
    setSaveError(null);
    const f = allForms.find(form => form.id === formId);
    if (!f) {
      setLoading(false);
      return;
    }

    setFormName(f.name);

    try {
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
        const emptyMeasurement: MeasurementParamDetailDto = {
          id: 0,
          receptionId,
          formId,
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
        };
        setMeasurement(emptyMeasurement);
        setCrmSelections({});

        const initialData: Record<string, FormParamEntryValue> = {};
        params.forEach(p => {
          const test = allTests.find(t => t.id === p.testId);
          if (p.structureTypeId === 2) {
            initialData[p.code] = [];
          } else if (test?.structureTypeId === 3) {
            const existing = isRecord(initialData[p.code]) ? (initialData[p.code] as DictParamValue) : {};
            const tv = test.testValues?.find(v => v.keyIdx === p.keyIdx);
            const dictKey = tv?.key || `k${p.keyIdx}`;
            existing[dictKey] = null;
            initialData[p.code] = existing;
          } else {
            initialData[p.code] = p.defaultValue ?? null;
          }
        });
        reset({ values: initialData });
      } else {
        const data = await measurementsService.getMeasurementParam(measurementId);
        setMeasurement(data);
        setCrmSelections(data.crmSelections || {});

        const combinedData: Record<string, FormParamEntryValue> = {
          ...(data.measurementData as Record<string, FormParamEntryValue>)
        };

        params.forEach(p => {
          const test = allTests.find(t => t.id === p.testId);
          if (p.structureTypeId === 2 && !Array.isArray(combinedData[p.code])) {
            combinedData[p.code] = [];
          } else if (test?.structureTypeId === 3) {
            const dictObj: DictParamValue = isRecord(combinedData[p.code])
              ? { ...(combinedData[p.code] as DictParamValue) }
              : {};
            const tv = test.testValues?.find(v => v.keyIdx === p.keyIdx);
            const dictKey = tv?.key || `k${p.keyIdx}`;
            if (dictObj[dictKey] === undefined) {
              dictObj[dictKey] = null;
            }
            combinedData[p.code] = dictObj;
          } else if (combinedData[p.code] === undefined) {
            combinedData[p.code] = null;
          }
        });

        reset({ values: combinedData });
      }
    } catch (err) {
      console.error('Failed to load measurement form data for editing:', err);
      setSaveError('Failed to load form parameters.');
    } finally {
      setLoading(false);
    }
  }, [allForms, allTests, currentUser, formId, measurementId, receptionId, reset]);

  useEffect(() => {
    void loadInitialData();
  }, [loadInitialData]);

  const nonArrayParams = useMemo(
    () => formParamValues.filter(p => p.structureTypeId !== 2),
    [formParamValues]
  );

  const nonArrayEntries = useMemo(() => {
    type Entry =
      | { kind: 'single'; param: FormParamValueDto; test: TestDto | null }
      | { kind: 'dictionary'; testId: number; code: string; test: TestDto; params: FormParamValueDto[] };

    const entries: Entry[] = [];
    const dictMap = new Map<
      string,
      { kind: 'dictionary'; testId: number; code: string; test: TestDto; params: FormParamValueDto[] }
    >();

    nonArrayParams.forEach(param => {
      const test = allTests.find(t => t.id === param.testId) ?? null;
      if (test && test.structureTypeId === 3) {
        const groupKey = `${param.testId}:${param.code}`;
        const existing = dictMap.get(groupKey);
        if (existing) {
          existing.params.push(param);
        } else {
          const group = {
            kind: 'dictionary' as const,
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

  const standaloneArrayParams = useMemo(
    () => formParamValues.filter(p => p.structureTypeId === 2 && !p.codeRelatedArrays),
    [formParamValues]
  );

  const groupedArrayParams = useMemo(() => {
    const groups: Record<string, FormParamValueDto[]> = {};
    formParamValues
      .filter(p => p.structureTypeId === 2 && p.codeRelatedArrays)
      .forEach(p => {
        const key = p.codeRelatedArrays!;
        if (!groups[key]) groups[key] = [];
        groups[key].push(p);
      });
    return groups;
  }, [formParamValues]);

  const openCrmDialog = async (params: FormParamValueDto[], test: TestDto | null) => {
    if (params.length === 0) return;
    const primary = params[0];
    setActiveCrmParams(params);
    setActiveCrmTest(test);
    setShowCrmDialog(true);
    setCrmLoading(true);
    try {
      const requiredIdx =
        test?.structureTypeId === 3 ? params.map(p => p.keyIdx ?? 0) : undefined;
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
      const currentEntry = watchedValues[primary.code];
      const updatedDict: DictParamValue = isRecord(currentEntry)
        ? { ...(currentEntry as DictParamValue) }
        : {};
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
      setValue(`values.${primary.code}`, updatedDict, { shouldDirty: true, shouldValidate: true });
    } else {
      const rawVal =
        item.values && item.values['0'] !== undefined ? item.values['0'] : item.value;
      setValue(`values.${primary.code}`, rawVal, { shouldDirty: true, shouldValidate: true });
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

  const getParamEnums = (param: FormParamValueDto) => {
    const test = allTests.find(t => t.id === param.testId);
    const tv =
      test?.testValues?.find(v => v.keyIdx === (param.keyIdx ?? 0)) ||
      test?.testValues?.[param.keyIdx ?? 0] ||
      test?.testValues?.[0];
    return getEnumItems(tv?.enums);
  };

  const getDisplayValue = (param: FormParamValueDto, val: unknown): string => {
    const test = allTests.find(t => t.id === param.testId);
    const isDict = test?.structureTypeId === 3;
    const tv = isDict ? test?.testValues?.find(v => v.keyIdx === param.keyIdx) : null;
    const dictKey = tv?.key || (isDict ? `k${param.keyIdx}` : null);

    const actualVal = isDict
      ? isRecord(val) && dictKey
        ? val[dictKey]
        : null
      : val;

    if (isEmptyValue(actualVal)) return '-';
    if (param.typeId === 3) {
      return actualVal === 1 || actualVal === true || String(actualVal) === '1' ? 'Yes' : 'No';
    }
    if (param.typeId === 4) {
      const enums = getParamEnums(param);
      return enums.find(e => String(e.value) === String(actualVal))?.name || String(actualVal);
    }
    return String(actualVal);
  };

  const getFieldError = (code: string, dictKey?: string): string | undefined => {
    const valuesErrors = errors.values as Record<string, unknown> | undefined;
    if (!valuesErrors) return undefined;
    const entry = valuesErrors[code];
    if (!entry) return undefined;
    if (dictKey && isRecord(entry)) {
      const sub = entry[dictKey];
      if (isRecord(sub) && typeof sub.message === 'string') return sub.message;
      return undefined;
    }
    if (isRecord(entry) && typeof entry.message === 'string') return entry.message;
    return undefined;
  };

  const renderControl = (param: FormParamValueDto, disabled: boolean = false) => {
    const test = allTests.find(t => t.id === param.testId);
    const isDict = test?.structureTypeId === 3;
    const tv = isDict ? test?.testValues?.find(v => v.keyIdx === param.keyIdx) : null;
    const dictKey = tv?.key || (isDict ? `k${param.keyIdx}` : null);
    const entry = watchedValues[param.code];
    const value: ScalarParamValue = isDict
      ? (isRecord(entry) && dictKey ? (entry[dictKey] as ScalarParamValue) : null)
      : ((entry as ScalarParamValue) ?? null);
    const typeId = isDict ? (tv?.typeId ?? param.typeId) : param.typeId;
    const inputId = isDict ? `${param.code}-${param.keyIdx ?? 0}` : param.code;

    const handleChange = (raw: string) => {
      let nextVal: ScalarParamValue;
      if (typeId === 1 || typeId === 2) {
        nextVal = toNumericOrNull(raw);
      } else {
        nextVal = raw === '' ? null : raw;
      }

      if (isDict && dictKey) {
        const currentDict: DictParamValue = isRecord(entry) ? { ...(entry as DictParamValue) } : {};
        currentDict[dictKey] = nextVal;
        setValue(`values.${param.code}`, currentDict, { shouldDirty: true, shouldValidate: true });
      } else {
        setValue(`values.${param.code}`, nextVal, { shouldDirty: true, shouldValidate: true });
      }
    };

    switch (typeId) {
      case 1:
        return (
          <input
            id={inputId}
            type="number"
            step="1"
            value={value ?? ''}
            onChange={e => handleChange(e.target.value)}
            disabled={disabled}
            className="form-control"
          />
        );
      case 2:
        return (
          <input
            id={inputId}
            type="number"
            step="any"
            value={value ?? ''}
            onChange={e => handleChange(e.target.value)}
            disabled={disabled}
            className="form-control"
          />
        );
      case 3:
        return (
          <select
            id={inputId}
            value={value ?? ''}
            onChange={e => handleChange(e.target.value)}
            disabled={disabled}
            className="form-control"
          >
            <option value="">-- No Selection --</option>
            <option value="1">Yes</option>
            <option value="0">No</option>
          </select>
        );
      case 4:
        return (
          <select
            id={inputId}
            value={value ?? ''}
            onChange={e => handleChange(e.target.value)}
            disabled={disabled}
            className="form-control"
          >
            <option value="">-- Select --</option>
            {getParamEnums(param).map(enumItem => (
              <option key={enumItem.value} value={enumItem.value}>
                {enumItem.name}
              </option>
            ))}
          </select>
        );
      default:
        return (
          <input
            id={inputId}
            type="text"
            value={value ?? ''}
            onChange={e => handleChange(e.target.value)}
            disabled={disabled}
            className="form-control"
          />
        );
    }
  };

  const openArrayItemDialog = (param: FormParamValueDto) => {
    setEditingArrayIndex(-1);
    setInitialArrayItemValue({});
    if (param.codeRelatedArrays) {
      setGroupedParamsForDialog(
        formParamValues.filter(
          p => p.structureTypeId === 2 && p.codeRelatedArrays === param.codeRelatedArrays
        )
      );
    } else {
      setGroupedParamsForDialog([param]);
    }
    setShowArrayItemDialog(true);
  };

  const editArrayItem = (param: FormParamValueDto, idx: number) => {
    setEditingArrayIndex(idx);
    const group = param.codeRelatedArrays
      ? formParamValues.filter(
          p => p.structureTypeId === 2 && p.codeRelatedArrays === param.codeRelatedArrays
        )
      : [param];

    setGroupedParamsForDialog(group);
    const vals: Record<string, ScalarParamValue> = {};
    group.forEach(p => {
      const entry = watchedValues[p.code];
      vals[p.code] = Array.isArray(entry) ? (entry[idx] ?? null) : null;
    });
    setInitialArrayItemValue(vals);
    setShowArrayItemDialog(true);
  };

  const handleArrayItemSave = (itemValues: Record<string, ScalarParamValue>) => {
    groupedParamsForDialog.forEach(p => {
      const entry = watchedValues[p.code];
      const list: ArrayParamValue = Array.isArray(entry) ? [...entry] : [];
      if (editingArrayIndex === -1) {
        list.push(itemValues[p.code]);
      } else {
        list[editingArrayIndex] = itemValues[p.code];
      }
      setValue(`values.${p.code}`, list, { shouldDirty: true, shouldValidate: true });
    });
    setShowArrayItemDialog(false);
  };

  const deleteArrayItem = (param: FormParamValueDto, idx: number) => {
    const group = param.codeRelatedArrays
      ? formParamValues.filter(
          p => p.structureTypeId === 2 && p.codeRelatedArrays === param.codeRelatedArrays
        )
      : [param];

    group.forEach(p => {
      const entry = watchedValues[p.code];
      const list: ArrayParamValue = Array.isArray(entry) ? [...entry] : [];
      list.splice(idx, 1);
      setValue(`values.${p.code}`, list, { shouldDirty: true, shouldValidate: true });
    });
  };

  const onSubmit = async (formValues: FormValues) => {
    if (!measurement || !currentUser) return;
    setIsSaving(true);
    setSaveError(null);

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

      const dataToSave: Record<string, unknown> = {};
      formParamValues.forEach(p => {
        const test = allTests.find(t => t.id === p.testId);
        const rawEntry = formValues.values[p.code];

        if (test?.structureTypeId === 3) {
          if (!isRecord(dataToSave[p.code])) {
            dataToSave[p.code] = {};
          }
          const dictTarget = dataToSave[p.code] as Record<string, unknown>;
          const valObj = isRecord(rawEntry) ? rawEntry : {};
          const tv = test.testValues?.find(v => v.keyIdx === p.keyIdx);
          const dictKey = tv?.key || `k${p.keyIdx}`;
          if (valObj[dictKey] !== undefined) {
            dictTarget[dictKey] = cleanNumeric(valObj[dictKey]);
          }
        } else if (p.structureTypeId === 2) {
          dataToSave[p.code] = cleanNumeric(Array.isArray(rawEntry) ? rawEntry : []);
        } else {
          dataToSave[p.code] = cleanNumeric(rawEntry);
        }
      });

      await measurementsService.updateMeasurementParam(finalId, {
        comments: measurement.comments || null,
        useDefaultEquipment: measurement.useDefaultEquipment,
        isReported: measurement.isReported,
        measurementData: dataToSave,
        crmSelections
      });

      onClose(true);
    } catch (err) {
      console.error('Failed to save measurement form data:', err);
      setSaveError(err instanceof Error ? err.message : 'Failed to save changes.');
    } finally {
      setIsSaving(false);
    }
  };

  return (
    <DetailView>
      <DetailViewHeader
        title={`Edit Measurements: ${formName}`}
        onBack={() => onClose(false)}
        breadcrumbs={breadcrumbs}
      />
      <DetailViewContent>
        {loading || !measurement ? (
          <p className={styles.loadingText}>Loading measurement form...</p>
        ) : (
          <form onSubmit={handleSubmit(onSubmit)} className={styles.editFormContainer} noValidate>
            <h2 className={styles.sectionHeading}>Form Data</h2>

            {saveError && <div className={styles.formErrorBanner}>{saveError}</div>}

            {nonArrayEntries.map(entry => {
              if (entry.kind === 'dictionary') {
                const isCrm = entry.test.forCertifiedReference;
                return (
                  <div
                    key={`dict-${entry.testId}-${entry.code}`}
                    className={styles.dictionaryGroup}
                  >
                    <div className={styles.dictionaryGroupHeader}>
                      <h3 className={styles.dictionaryGroupTitle}>{entry.test.name}</h3>
                      {isCrm && (
                        <button
                          type="button"
                          onClick={() => void openCrmDialog(entry.params, entry.test)}
                          className="action-button secondary"
                        >
                          Get Value
                        </button>
                      )}
                    </div>
                    <div className={styles.dictionaryGroupItems}>
                      {entry.params.map(param => {
                        const tv = entry.test.testValues?.find(v => v.keyIdx === param.keyIdx);
                        const dictKey = tv?.key || `k${param.keyIdx}`;
                        const errMsg = getFieldError(param.code, dictKey);
                        return (
                          <div key={`${param.testId}-${param.keyIdx ?? 0}`} className="form-group">
                            <label htmlFor={`${param.code}-${param.keyIdx ?? 0}`}>
                              {formatTestLabelWithUnit(
                                entry.test,
                                param.keyIdx ?? 0,
                                param.name,
                                param.unitName
                              )}
                            </label>
                            {renderControl(param, Boolean(isCrm))}
                            {errMsg && <div className={styles.validationError}>{errMsg}</div>}
                          </div>
                        );
                      })}
                    </div>
                  </div>
                );
              }

              const { param, test } = entry;
              const isCrm = test?.forCertifiedReference;
              const errMsg = getFieldError(param.code);
              return (
                <div key={`${param.testId}-${param.keyIdx ?? 0}`} className="form-group">
                  <label htmlFor={param.code}>
                    {formatTestLabelWithUnit(test, param.keyIdx ?? 0, param.name, param.unitName)}
                  </label>
                  <div className={styles.crmRow}>
                    <div className={styles.crmInputWrap}>
                      {renderControl(param, Boolean(isCrm))}
                    </div>
                    {isCrm && (
                      <button
                        type="button"
                        onClick={() => void openCrmDialog([param], test)}
                        className="action-button secondary"
                      >
                        Get Value
                      </button>
                    )}
                  </div>
                  {errMsg && <div className={styles.validationError}>{errMsg}</div>}
                </div>
              );
            })}

            {standaloneArrayParams.map(param => {
              const test = allTests.find(t => t.id === param.testId);
              const entry = watchedValues[param.code];
              const list: ArrayParamValue = Array.isArray(entry) ? entry : [];
              const errMsg = getFieldError(param.code);
              return (
                <div key={param.testId} className={`form-group ${styles.arraySection}`}>
                  <div className={styles.arrayHeader}>
                    <p className={styles.arrayTitle}>
                      Array parameter: {formatTestNameWithUnit(test, param.keyIdx ?? 0, param.name)}
                    </p>
                    <button
                      type="button"
                      onClick={() => openArrayItemDialog(param)}
                      className="action-button primary small-button"
                    >
                      +
                    </button>
                  </div>
                  <table className="data-table">
                    <tbody>
                      {list.map((val, idx) => (
                        <tr key={idx}>
                          <td>{getDisplayValue(param, val)}</td>
                          <td>
                            <div className={styles.actionCell}>
                              <button
                                type="button"
                                onClick={() => editArrayItem(param, idx)}
                                className="action-button edit-button small-button"
                              >
                                Edit
                              </button>
                              <button
                                type="button"
                                onClick={() => deleteArrayItem(param, idx)}
                                className="action-button delete-button small-button"
                              >
                                Delete
                              </button>
                            </div>
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                  {errMsg && <div className={styles.validationError}>{errMsg}</div>}
                </div>
              );
            })}

            {Object.entries(groupedArrayParams).map(([groupKey, group]) => {
              const firstEntry = watchedValues[group[0].code];
              const rowCount = Array.isArray(firstEntry) ? firstEntry.length : 0;
              return (
                <div key={groupKey} className={`form-group ${styles.arraySection}`}>
                  <div className={styles.arrayHeader}>
                    <p className={styles.arrayTitle}>Array parameter group: {groupKey}</p>
                    <button
                      type="button"
                      onClick={() => openArrayItemDialog(group[0])}
                      className="action-button primary small-button"
                    >
                      +
                    </button>
                  </div>
                  <table className="data-table">
                    <thead>
                      <tr>
                        {group.map(p => {
                          const test = allTests.find(t => t.id === p.testId);
                          return (
                            <th key={p.testId}>
                              {formatTestNameWithUnit(test, p.keyIdx ?? 0, p.name)}
                            </th>
                          );
                        })}
                        <th>Actions</th>
                      </tr>
                    </thead>
                    <tbody>
                      {Array.from({ length: rowCount }).map((_, idx) => (
                        <tr key={idx}>
                          {group.map(p => {
                            const colEntry = watchedValues[p.code];
                            const cellVal = Array.isArray(colEntry) ? colEntry[idx] : null;
                            return <td key={p.testId}>{getDisplayValue(p, cellVal)}</td>;
                          })}
                          <td>
                            <div className={styles.actionCell}>
                              <button
                                type="button"
                                onClick={() => editArrayItem(group[0], idx)}
                                className="action-button edit-button small-button"
                              >
                                Edit
                              </button>
                              <button
                                type="button"
                                onClick={() => deleteArrayItem(group[0], idx)}
                                className="action-button delete-button small-button"
                              >
                                Delete
                              </button>
                            </div>
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              );
            })}

            <div className={styles.actionsBar}>
              <button type="submit" disabled={isSaving} className="action-button primary">
                {isSaving ? 'Saving...' : 'Save Changes'}
              </button>
              <button
                type="button"
                onClick={() => onClose(false)}
                disabled={isSaving}
                className="action-button secondary"
              >
                Cancel
              </button>
            </div>
          </form>
        )}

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
      </DetailViewContent>
    </DetailView>
  );
};

export default TestFormEditDetailView;
