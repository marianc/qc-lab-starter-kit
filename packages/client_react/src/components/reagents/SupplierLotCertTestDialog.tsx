import React, { useState, useEffect, useCallback } from 'react';
import { useForm, useFieldArray } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import axios from 'axios';
import { Dialog, DialogHeader, DialogContent, DialogFooter } from '@/components/common/ui';
import type { TestDto } from '@/types/test';
import {
  getTestTypeId,
  getTestUnitName,
  getTestEnums,
  getTestValueTypeId,
  getTestValueEnums,
  isDictionaryTest,
} from '@/types/test';
import type {
  ReagentSupplierLotCertTestDto,
  UpsertReagentSupplierLotCertTestDto,
} from '@/types/reagent';
import type { MaterialTestDto } from '@/types/material';
import testsService from '@/services/testsService';
import materialsService from '@/services/materialsService';
import reagentsService from '@/services/reagentsService';
import {
  supplierLotCertTestSchema,
  type SupplierLotCertTestFormValues,
  type SupplierLotTestValueItemFormValues,
} from '@/lib/schemas/reagent';
import { getEnumItems } from '@/lib/utils';
import styles from './SupplierLotCertTestDialog.module.css';

interface SupplierLotCertTestDialogProps {
  controlCodeId: number;
  materialId: number;
  existingTest: ReagentSupplierLotCertTestDto | null;
  onClose: (saved: boolean) => void;
}

const buildFormItemsForTest = (
  test: TestDto,
  existingTest: ReagentSupplierLotCertTestDto | null
): SupplierLotTestValueItemFormValues[] => {
  const existingMap = new Map(
    existingTest && existingTest.testId === test.id
      ? existingTest.values.map((v) => [v.idx, v])
      : []
  );

  if (isDictionaryTest(test)) {
    const sortedValues = [...(test.testValues ?? [])].sort((a, b) => a.keyIdx - b.keyIdx);
    return sortedValues.map((tv) => {
      const existing = existingMap.get(tv.keyIdx);
      return {
        idx: tv.keyIdx,
        key: tv.key,
        note: tv.note ?? null,
        typeId: tv.typeId,
        unitName: tv.unitName ?? null,
        value: existing ? String(existing.value) : '',
        uncertaintyValue:
          existing?.uncertaintyValue !== null && existing?.uncertaintyValue !== undefined
            ? String(existing.uncertaintyValue)
            : '',
        coverageFactorK:
          existing?.coverageFactorK !== null && existing?.coverageFactorK !== undefined
            ? String(existing.coverageFactorK)
            : '',
      };
    });
  }

  const existing = existingMap.get(0);
  return [
    {
      idx: 0,
      key: '',
      note: null,
      typeId: getTestTypeId(test) ?? 2,
      unitName: getTestUnitName(test) ?? null,
      value: existing ? String(existing.value) : '',
      uncertaintyValue:
        existing?.uncertaintyValue !== null && existing?.uncertaintyValue !== undefined
          ? String(existing.uncertaintyValue)
          : '',
      coverageFactorK:
        existing?.coverageFactorK !== null && existing?.coverageFactorK !== undefined
          ? String(existing.coverageFactorK)
          : '',
    },
  ];
};

const SupplierLotCertTestDialog: React.FC<SupplierLotCertTestDialogProps> = ({
  controlCodeId,
  materialId,
  existingTest,
  onClose,
}) => {
  const [certReferenceTests, setCertReferenceTests] = useState<TestDto[]>([]);
  const [materialTests, setMaterialTests] = useState<MaterialTestDto[]>([]);
  const [error, setError] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);

  const {
    register,
    control,
    handleSubmit,
    reset,
    watch,
    setValue,
    formState: { errors },
  } = useForm<SupplierLotCertTestFormValues>({
    resolver: zodResolver(supplierLotCertTestSchema),
    defaultValues: {
      testId: 0,
      structureTypeId: 1,
      traceabilityStatement: '',
      values: [],
    },
  });

  const { fields } = useFieldArray({
    control,
    name: 'values',
  });

  const watchTestId = watch('testId');
  const testDetails = certReferenceTests.find((t) => t.id === Number(watchTestId));
  const isDict = isDictionaryTest(testDetails);

  useEffect(() => {
    const fetchTests = async () => {
      try {
        const [tests, matTests] = await Promise.all([
          testsService.getCertifiedReferenceTests(),
          materialsService.getMaterialTests(materialId),
        ]);
        setCertReferenceTests(tests);
        setMaterialTests(matTests);

        if (existingTest) {
          const matchedTest = tests.find((t) => t.id === existingTest.testId);
          reset({
            testId: existingTest.testId,
            structureTypeId: matchedTest?.structureTypeId ?? existingTest.structureTypeId,
            traceabilityStatement: existingTest.traceabilityStatement ?? '',
            values: matchedTest
              ? buildFormItemsForTest(matchedTest, existingTest)
              : existingTest.values.map((v) => ({
                  idx: v.idx,
                  key: v.key ?? '',
                  note: v.note ?? null,
                  typeId: v.typeId,
                  unitName: v.unitName ?? null,
                  value: String(v.value),
                  uncertaintyValue:
                    v.uncertaintyValue !== null && v.uncertaintyValue !== undefined
                      ? String(v.uncertaintyValue)
                      : '',
                  coverageFactorK:
                    v.coverageFactorK !== null && v.coverageFactorK !== undefined
                      ? String(v.coverageFactorK)
                      : '',
                })),
          });
        } else {
          reset({
            testId: 0,
            structureTypeId: 1,
            traceabilityStatement: '',
            values: [],
          });
        }
      } catch (err) {
        console.error('Failed to fetch certified reference tests or material tests', err);
        setError('Failed to load tests.');
      }
    };
    fetchTests();
  }, [existingTest, materialId, reset]);

  const materialTestIds = new Set(materialTests.map((t) => t.id));
  const availableTests = certReferenceTests.filter((t) => {
    if (existingTest && t.id === existingTest.testId) return true;
    return materialTestIds.has(t.id);
  });

  const onTestChanged = useCallback(
    (e: React.ChangeEvent<HTMLSelectElement>) => {
      const selectedId = Number.parseInt(e.target.value, 10);
      const selectedTest = certReferenceTests.find((t) => t.id === selectedId);
      setValue('testId', selectedId, { shouldValidate: true });
      setValue('structureTypeId', selectedTest?.structureTypeId ?? 1);
      setValue('values', selectedTest ? buildFormItemsForTest(selectedTest, null) : [], {
        shouldValidate: false,
      });
    },
    [certReferenceTests, setValue]
  );

  const renderValueControl = (index: number, keyIdx: number) => {
    const fieldName = `values.${index}.value` as const;
    const fieldError = errors.values?.[index]?.value;
    const className = `form-control ${fieldError ? 'invalid' : ''}`;

    if (!testDetails) {
      return <input type="text" className="form-control" disabled />;
    }

    const typeId = isDict ? getTestValueTypeId(testDetails, keyIdx) : getTestTypeId(testDetails);
    const enums = isDict ? getTestValueEnums(testDetails, keyIdx) : getTestEnums(testDetails);

    switch (typeId) {
      case 1:
        return <input type="number" step="1" className={className} {...register(fieldName)} />;
      case 2:
        return <input type="number" step="any" className={className} {...register(fieldName)} />;
      case 3:
        return (
          <select className={className} {...register(fieldName)}>
            <option value="">-- Select --</option>
            <option value="1">Yes</option>
            <option value="0">No</option>
          </select>
        );
      case 4:
        return (
          <select className={className} {...register(fieldName)}>
            <option value="">-- Select --</option>
            {getEnumItems(enums ?? undefined)?.map((e) => (
              <option key={e.value} value={String(e.value)}>
                {e.name}
              </option>
            ))}
          </select>
        );
      default:
        return <input type="text" className={className} {...register(fieldName)} />;
    }
  };

  const onSubmit = async (formValues: SupplierLotCertTestFormValues) => {
    const filledValues = formValues.values
      .filter((item) => item.value.trim() !== '')
      .map((item) => {
        const uncertaintyTrimmed = item.uncertaintyValue.trim();
        const coverageTrimmed = item.coverageFactorK.trim();
        return {
          idx: item.idx,
          value: Number(item.value.trim()),
          uncertaintyValue: uncertaintyTrimmed !== '' ? Number(uncertaintyTrimmed) : null,
          coverageFactorK: coverageTrimmed !== '' ? Number(coverageTrimmed) : null,
        };
      });

    const dto: UpsertReagentSupplierLotCertTestDto = {
      testId: Number(formValues.testId),
      traceabilityStatement: formValues.traceabilityStatement?.trim() || null,
      values: filledValues,
    };

    setSubmitting(true);
    setError(null);
    try {
      await reagentsService.upsertSupplierLotCertTest(controlCodeId, dto);
      onClose(true);
    } catch (err: unknown) {
      console.error('Failed to save certification test', err);
      if (axios.isAxiosError<{ msg?: string }>(err) && err.response?.data?.msg) {
        setError(err.response.data.msg);
      } else {
        setError('Failed to save certification test value.');
      }
    } finally {
      setSubmitting(false);
    }
  };

  const arrayLevelError =
    errors.values && !Array.isArray(errors.values)
      ? errors.values.message ?? errors.values.root?.message
      : undefined;

  return (
    <Dialog open={true} onClose={() => onClose(false)} className={isDict ? styles.dialogWide : undefined}>
      <DialogHeader>
        {existingTest ? 'Edit CRM Test Value' : 'Add CRM Test Value'}
      </DialogHeader>
      <DialogContent>
        {error && <div className={`error-message ${styles.errorBanner}`}>{error}</div>}
        <form id="cert-test-form" onSubmit={handleSubmit(onSubmit)} className={styles.form}>
          <div className="form-group">
            <label>Test *</label>
            {existingTest ? (
              <span>
                {testDetails
                  ? getTestUnitName(testDetails) && !isDictionaryTest(testDetails)
                    ? `${testDetails.name} [${getTestUnitName(testDetails)}]`
                    : testDetails.name
                  : existingTest.testName || 'Unknown'}
              </span>
            ) : (
              <select
                className={`form-control ${errors.testId ? 'invalid' : ''}`}
                value={watchTestId}
                onChange={onTestChanged}
              >
                <option value={0} disabled>
                  Select test...
                </option>
                {availableTests.map((t) => {
                  const unitName = !isDictionaryTest(t) ? getTestUnitName(t) : null;
                  const typeTag = isDictionaryTest(t) ? ' {dictionary}' : '';
                  const displayName = unitName ? `${t.name} [${unitName}]` : `${t.name}${typeTag}`;
                  return (
                    <option key={t.id} value={t.id}>
                      {displayName}
                    </option>
                  );
                })}
              </select>
            )}
            {errors.testId?.message && (
              <div className="validation-message">{errors.testId.message}</div>
            )}
          </div>

          {testDetails && isDict ? (
            <div className={styles.dictionarySection}>
              <label>Dictionary Items *</label>
              <p className={styles.dictionaryHint}>
                Fill the value for at least 2 items. Leave unused items blank to ignore them.
              </p>
              <div className={styles.dictionaryTableWrapper}>
                <table className={styles.dictionaryTable}>
                  <thead>
                    <tr>
                      <th>Item</th>
                      <th>Value</th>
                      <th>Uncertainty</th>
                      <th>Coverage Factor (k)</th>
                    </tr>
                  </thead>
                  <tbody>
                    {fields.map((field, index) => {
                      const itemLabel = field.note || field.key || `Item ${field.idx}`;
                      const itemError = errors.values?.[index];
                      return (
                        <tr key={field.id}>
                          <td>
                            <div className={styles.itemMeta}>
                              <span className={styles.itemName}>
                                {field.unitName ? `${itemLabel} [${field.unitName}]` : itemLabel}
                              </span>
                              {field.key && <span className={styles.itemKey}>{field.key}</span>}
                            </div>
                          </td>
                          <td>
                            {renderValueControl(index, field.idx)}
                            {itemError?.value?.message && (
                              <div className="validation-message">{itemError.value.message}</div>
                            )}
                          </td>
                          <td>
                            <input
                              type="number"
                              step="any"
                              className={`form-control ${itemError?.uncertaintyValue ? 'invalid' : ''}`}
                              {...register(`values.${index}.uncertaintyValue`)}
                            />
                            {itemError?.uncertaintyValue?.message && (
                              <div className="validation-message">
                                {itemError.uncertaintyValue.message}
                              </div>
                            )}
                          </td>
                          <td>
                            <input
                              type="number"
                              step="any"
                              className={`form-control ${itemError?.coverageFactorK ? 'invalid' : ''}`}
                              {...register(`values.${index}.coverageFactorK`)}
                            />
                            {itemError?.coverageFactorK?.message && (
                              <div className="validation-message">
                                {itemError.coverageFactorK.message}
                              </div>
                            )}
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
              {arrayLevelError && <div className="validation-message">{arrayLevelError}</div>}
            </div>
          ) : (
            <>
              <div className="form-group">
                <label>Value *</label>
                {renderValueControl(0, 0)}
                {errors.values?.[0]?.value?.message && (
                  <div className="validation-message">{errors.values[0].value.message}</div>
                )}
              </div>

              <div className="form-group">
                <label>Uncertainty Value</label>
                <input
                  type="number"
                  step="any"
                  className={`form-control ${errors.values?.[0]?.uncertaintyValue ? 'invalid' : ''}`}
                  {...register('values.0.uncertaintyValue')}
                />
                {errors.values?.[0]?.uncertaintyValue?.message && (
                  <div className="validation-message">
                    {errors.values[0].uncertaintyValue.message}
                  </div>
                )}
              </div>

              <div className="form-group">
                <label>Coverage Factor (k)</label>
                <input
                  type="number"
                  step="any"
                  className={`form-control ${errors.values?.[0]?.coverageFactorK ? 'invalid' : ''}`}
                  {...register('values.0.coverageFactorK')}
                />
                {errors.values?.[0]?.coverageFactorK?.message && (
                  <div className="validation-message">
                    {errors.values[0].coverageFactorK.message}
                  </div>
                )}
              </div>
            </>
          )}

          <div className="form-group">
            <label>Traceability Statement</label>
            <textarea
              className={`form-control ${errors.traceabilityStatement ? 'invalid' : ''}`}
              {...register('traceabilityStatement')}
              rows={3}
            />
            {errors.traceabilityStatement?.message && (
              <div className="validation-message">{errors.traceabilityStatement.message}</div>
            )}
          </div>
        </form>
      </DialogContent>
      <DialogFooter>
        <button type="submit" form="cert-test-form" className="action-button primary" disabled={submitting}>
          {submitting ? 'Saving...' : 'Save'}
        </button>
        <button type="button" onClick={() => onClose(false)} className="action-button secondary" disabled={submitting}>
          Cancel
        </button>
      </DialogFooter>
    </Dialog>
  );
};

export default SupplierLotCertTestDialog;
