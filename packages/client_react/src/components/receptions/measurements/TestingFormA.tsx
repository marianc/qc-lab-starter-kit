import React, { useEffect, useState, useCallback } from 'react';
import { useForm, type Resolver } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { useAuthStore } from '@/store/authStore';
import { DetailView, DetailViewHeader, DetailViewContent } from '@/components/common/ui';
import styles from './TestingFormA.module.css';
import type { TestDto } from '@/types/test';
import { isArrayTest, getTestEnums, formatTestLabelWithUnit } from '@/types/test';
import type { FormDto } from '@/types/form';
import type { ReceptionDetailDto } from '@/types/reception';
import type { MeasurementParamDetailDto } from '@/types/measurement';
import measurementsService from '@/services/measurementsService';
import { getEnumItems, type EnumItem } from '@/lib/utils';

export interface TestingFormAProps {
  measurementId: number;
  formId: number;
  receptionId: number;
  onClose: (saved?: boolean) => void;
  breadcrumbs: string[];
  allTests: TestDto[];
  allForms: FormDto[];
  reception: ReceptionDetailDto;
}

const testingFormASchema = z.object({
  param_aa: z.number().nullable().optional(),
  param_ab: z.number().nullable().optional(),
  param_ac: z.string().nullable().optional(),
  param_ad: z.number().nullable().optional(),
  param_ae: z.string().nullable().optional(),
  param_af: z.number().nullable().optional()
});

type TestingFormAValues = z.infer<typeof testingFormASchema>;

const toNumberOrNull = (val: unknown): number | null => {
  if (val === null || val === undefined || val === '') return null;
  if (typeof val === 'number') return Number.isNaN(val) ? null : val;
  const parsed = Number(val);
  return Number.isNaN(parsed) ? null : parsed;
};

const toStringOrNull = (val: unknown): string | null => {
  if (val === null || val === undefined || val === '') return null;
  return String(val);
};

const cleanNumericData = (val: unknown, isArray: boolean): unknown => {
  if (isArray) {
    if (Array.isArray(val)) {
      return val.map(item => toNumberOrNull(item));
    }
    return val !== null && val !== undefined ? [toNumberOrNull(val)] : [];
  }
  return toNumberOrNull(val);
};

const TestingFormA: React.FC<TestingFormAProps> = ({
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
  const [enumParamAc, setEnumParamAc] = useState<EnumItem[]>([]);
  const [formName, setFormName] = useState('Testing Form A');
  const [loading, setLoading] = useState(true);
  const [isSaving, setIsSaving] = useState(false);
  const [saveError, setSaveError] = useState<string | null>(null);

  const {
    watch,
    setValue,
    reset,
    handleSubmit,
    formState: { errors }
  } = useForm<TestingFormAValues>({
    resolver: zodResolver(testingFormASchema) as unknown as Resolver<TestingFormAValues>,
    defaultValues: {
      param_aa: null,
      param_ab: null,
      param_ac: null,
      param_ad: null,
      param_ae: null,
      param_af: null
    }
  });

  const values = watch();

  const loadInitialData = useCallback(async () => {
    setLoading(true);
    setSaveError(null);

    const f = allForms.find(form => form.id === formId);
    if (f) {
      setFormName(f.name);
    }

    const test8 = allTests.find(t => t.id === 8);
    const enums8 = test8 ? getTestEnums(test8) : null;
    if (enums8) {
      setEnumParamAc(getEnumItems(enums8));
    }

    if (measurementId === 0) {
      setMeasurement({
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
      });
      reset({
        param_aa: null,
        param_ab: null,
        param_ac: null,
        param_ad: null,
        param_ae: null,
        param_af: null
      });
      setLoading(false);
      return;
    }

    try {
      const data = await measurementsService.getMeasurementParam(measurementId);
      setMeasurement(data);
      const md = data.measurementData;
      reset({
        param_aa: toNumberOrNull(md.param_aa),
        param_ab: toNumberOrNull(md.param_ab),
        param_ac: toStringOrNull(md.param_ac),
        param_ad: toNumberOrNull(md.param_ad),
        param_ae: toStringOrNull(md.param_ae),
        param_af: toNumberOrNull(md.param_af)
      });
    } catch (err) {
      console.error('Failed to fetch measurement param:', err);
      setSaveError('Failed to load form parameters.');
    } finally {
      setLoading(false);
    }
  }, [allForms, allTests, currentUser, formId, measurementId, receptionId, reset]);

  useEffect(() => {
    void loadInitialData();
  }, [loadInitialData]);

  const getParamLabel = (code: string, defaultLabel: string): string => {
    const test = allTests.find(t => t.code === code);
    if (test) {
      return formatTestLabelWithUnit(test, 0, defaultLabel);
    }
    const f = allForms.find(form => form.id === formId);
    const fp = f?.formParamValues?.find(p => {
      const t = allTests.find(dt => dt.id === p.testId);
      return t?.code === code;
    });
    if (fp) {
      const foundTest = allTests.find(t => t.id === fp.testId);
      if (foundTest) {
        return formatTestLabelWithUnit(foundTest, fp.keyIdx ?? 0, defaultLabel);
      }
    }
    return formatTestLabelWithUnit(null, 0, defaultLabel);
  };

  const onSubmit = async (formValues: TestingFormAValues) => {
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

      const rawMap: Record<string, unknown> = {
        param_aa: formValues.param_aa,
        param_ab: formValues.param_ab,
        param_ac: formValues.param_ac,
        param_ad: formValues.param_ad,
        param_ae: formValues.param_ae,
        param_af: formValues.param_af
      };

      const dataToSave: Record<string, unknown> = {};
      const form = allForms.find(f => f.id === formId);
      if (form?.formParamValues && form.formParamValues.length > 0) {
        const nonCalculatedParams = form.formParamValues
          .filter(p => !p.isCalculated)
          .map(p => {
            const test = allTests.find(t => t.id === p.testId);
            return { code: test?.code, isArray: test ? isArrayTest(test) : false };
          })
          .filter((p): p is { code: string; isArray: boolean } => Boolean(p.code));

        nonCalculatedParams.forEach(p => {
          if (rawMap[p.code] !== undefined) {
            dataToSave[p.code] = cleanNumericData(rawMap[p.code], p.isArray);
          } else if (p.isArray) {
            dataToSave[p.code] = [];
          }
        });
      } else {
        Object.keys(rawMap).forEach(key => {
          dataToSave[key] = cleanNumericData(rawMap[key], false);
        });
      }

      await measurementsService.updateMeasurementParam(finalId, {
        comments: measurement.comments || null,
        useDefaultEquipment: measurement.useDefaultEquipment,
        isReported: measurement.isReported,
        measurementData: dataToSave
      });
      onClose(true);
    } catch (err) {
      console.error('Failed to save changes:', err);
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
          <form onSubmit={handleSubmit(onSubmit)} className={styles.testingFormA} noValidate>
            <h2 className={styles.sectionHeading}>Form A Data</h2>

            {saveError && <div className={styles.formErrorBanner}>{saveError}</div>}

            <div className={styles.formGrid}>
              <div className="form-group">
                <label htmlFor="param_aa">{getParamLabel('param_aa', 'Parameter AA:')}</label>
                <input
                  type="number"
                  id="param_aa"
                  step="any"
                  value={values.param_aa ?? ''}
                  onChange={e =>
                    setValue('param_aa', toNumberOrNull(e.target.value), {
                      shouldDirty: true,
                      shouldValidate: true
                    })
                  }
                  className="form-control"
                />
                {errors.param_aa?.message && (
                  <div className={styles.validationError}>{errors.param_aa.message}</div>
                )}
              </div>

              <div className="form-group">
                <label htmlFor="param_ab">{getParamLabel('param_ab', 'Parameter AB:')}</label>
                <input
                  type="number"
                  id="param_ab"
                  step="any"
                  value={values.param_ab ?? ''}
                  onChange={e =>
                    setValue('param_ab', toNumberOrNull(e.target.value), {
                      shouldDirty: true,
                      shouldValidate: true
                    })
                  }
                  className="form-control"
                />
                {errors.param_ab?.message && (
                  <div className={styles.validationError}>{errors.param_ab.message}</div>
                )}
              </div>

              <div className="form-group">
                <label htmlFor="param_ac">{getParamLabel('param_ac', 'Parameter AC:')}</label>
                <select
                  id="param_ac"
                  value={values.param_ac ?? ''}
                  onChange={e =>
                    setValue('param_ac', toStringOrNull(e.target.value), {
                      shouldDirty: true,
                      shouldValidate: true
                    })
                  }
                  className="form-control"
                >
                  <option value="">-- Select --</option>
                  {enumParamAc.map(item => (
                    <option key={item.value} value={item.value}>
                      {item.name}
                    </option>
                  ))}
                </select>
                {errors.param_ac?.message && (
                  <div className={styles.validationError}>{errors.param_ac.message}</div>
                )}
              </div>

              <div className="form-group">
                <label htmlFor="param_ad">{getParamLabel('param_ad', 'Parameter AD:')}</label>
                <input
                  type="number"
                  id="param_ad"
                  step="any"
                  value={values.param_ad ?? ''}
                  onChange={e =>
                    setValue('param_ad', toNumberOrNull(e.target.value), {
                      shouldDirty: true,
                      shouldValidate: true
                    })
                  }
                  className="form-control"
                />
                {errors.param_ad?.message && (
                  <div className={styles.validationError}>{errors.param_ad.message}</div>
                )}
              </div>

              <div className="form-group">
                <label htmlFor="param_ae">{getParamLabel('param_ae', 'Parameter AE:')}</label>
                <select
                  id="param_ae"
                  value={values.param_ae ?? ''}
                  onChange={e =>
                    setValue('param_ae', toStringOrNull(e.target.value), {
                      shouldDirty: true,
                      shouldValidate: true
                    })
                  }
                  className="form-control"
                >
                  <option value="">-- No Selection --</option>
                  <option value="1">Yes</option>
                  <option value="0">No</option>
                </select>
                {errors.param_ae?.message && (
                  <div className={styles.validationError}>{errors.param_ae.message}</div>
                )}
              </div>

              <div className="form-group">
                <label htmlFor="param_af">{getParamLabel('param_af', 'Parameter AF:')}</label>
                <input
                  type="number"
                  id="param_af"
                  step="any"
                  value={values.param_af ?? ''}
                  onChange={e =>
                    setValue('param_af', toNumberOrNull(e.target.value), {
                      shouldDirty: true,
                      shouldValidate: true
                    })
                  }
                  className="form-control"
                />
                {errors.param_af?.message && (
                  <div className={styles.validationError}>{errors.param_af.message}</div>
                )}
              </div>
            </div>

            <div className={styles.formActionsBar}>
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
      </DetailViewContent>
    </DetailView>
  );
};

export default TestingFormA;
