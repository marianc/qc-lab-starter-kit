import React, { useEffect, useState } from 'react';
import { useForm, useFieldArray } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { Dialog, DialogHeader, DialogContent, DialogFooter } from '../common/ui';
import styles from './TestDialog.module.css';
import type { TestDto, ValueTypeDto, TestStructureTypeDto } from '@/types/test';
import type { UnitDto } from '@/types/unit';
import type { NormDto } from '@/types/norm';
import type { SopDto } from '@/types/sop';
import unitsService from '@/services/unitsService';
import normsService from '@/services/normsService';
import sopsService from '@/services/sopsService';
import testsService from '@/services/testsService';
import { testSchema } from '@/lib/schemas/test';

interface TestDialogProps {
  open: boolean;
  testData?: TestDto | null;
  onSave: (data: TestDto) => void;
  onClose: () => void;
}

type TestValueFormValues = {
  keyIdx: number;
  key: string;
  note: string | null;
  typeId: number | null | undefined;
  enums?: string[] | null;
  enumListString: string | null;
  unitId: number | null;
  relativeUncertaintyPct: number | null;
  defaultCoverageFactorK: number | null;
};

type TestFormValues = {
  id: number;
  name: string;
  code: string;
  description: string | null;
  typeId: number | null | undefined;
  structureTypeId: number;
  isParam: boolean;
  forEnvironmentalControl: boolean;
  forCertification: boolean;
  relativeUncertaintyPct: number | null;
  defaultCoverageFactorK: number | null;
  forCertifiedReference: boolean;
  unitId: number | null;
  normId: number | null;
  normRef: string | null;
  sopId: number | null;
  nrOrd: number;
  enumListString: string | null;
  testValues: TestValueFormValues[];
};

const TestDialog: React.FC<TestDialogProps> = ({ open, testData, onSave, onClose }) => {
  const [isValidating, setIsValidating] = useState(false);
  const [units, setUnits] = useState<UnitDto[]>([]);
  const [norms, setNorms] = useState<NormDto[]>([]);
  const [valueTypes, setValueTypes] = useState<ValueTypeDto[]>([]);
  const [structureTypes, setStructureTypes] = useState<TestStructureTypeDto[]>([]);
  const [sops, setSops] = useState<SopDto[]>([]);
  const [isInitializing, setIsInitializing] = useState(false);
  const prevNormIdRef = React.useRef<number | null>(null);
  
  const {
    register,
    handleSubmit,
    reset,
    setError,
    clearErrors,
    getValues,
    watch,
    setValue,
    control,
    formState: { errors }
  } = useForm<TestFormValues>({
    resolver: zodResolver(testSchema) as any,
    defaultValues: {
      id: 0,
      name: '',
      code: '',
      description: null,
      typeId: undefined as any,
      structureTypeId: 1,
      isParam: false,
      forEnvironmentalControl: false,
      forCertification: false,
      relativeUncertaintyPct: null,
      defaultCoverageFactorK: null,
      forCertifiedReference: false,
      unitId: null,
      normId: null,
      normRef: null,
      sopId: null,
      nrOrd: 0,
      enumListString: null,
      testValues: [
        { keyIdx: 0, key: '', note: null, typeId: undefined as any, unitId: null, enumListString: '', relativeUncertaintyPct: null, defaultCoverageFactorK: null }
      ]
    }
  });

  const { fields, append, remove } = useFieldArray({
    control,
    name: 'testValues'
  });

  const watchNormId = watch('normId');
  const watchStructureTypeId = watch('structureTypeId');
  const watchForCertification = watch('forCertification');
  const watchForEnvironmentalControl = watch('forEnvironmentalControl');
  const watchForCertifiedReference = watch('forCertifiedReference');
  const watchIsParam = watch('isParam');

  useEffect(() => {
    if (watchForEnvironmentalControl) {
      if (getValues('forCertification')) {
        setValue('forCertification', false);
      }
      if (getValues('forCertifiedReference')) {
        setValue('forCertifiedReference', false);
      }
      if (!getValues('isParam')) {
        setValue('isParam', true);
      }
    }
  }, [watchForEnvironmentalControl, setValue, getValues]);

  useEffect(() => {
    if (watchForCertification) {
      if (getValues('forEnvironmentalControl')) {
        setValue('forEnvironmentalControl', false);
      }
    }
  }, [watchForCertification, setValue, getValues]);

  useEffect(() => {
    if ((watchStructureTypeId !== 1 && watchStructureTypeId !== 3) || watchIsParam || watchForEnvironmentalControl) {
      if (getValues('forCertifiedReference')) {
        setValue('forCertifiedReference', false);
      }
    }
  }, [watchStructureTypeId, watchIsParam, watchForEnvironmentalControl, setValue, getValues]);

  useEffect(() => {
    if (watchForCertifiedReference) {
      if (getValues('forEnvironmentalControl')) {
        setValue('forEnvironmentalControl', false);
      }
      if (getValues('isParam')) {
        setValue('isParam', false);
      }
      if (getValues('structureTypeId') !== 1 && getValues('structureTypeId') !== 3) {
        setValue('structureTypeId', 1);
      }
    }
  }, [watchForCertifiedReference, setValue, getValues]);

  // Manage test values array length based on structure type selection
  useEffect(() => {
    if (isInitializing) return;
    const currentValues = getValues('testValues') || [];
    if (watchStructureTypeId === 1 || watchStructureTypeId === 2) {
      if (currentValues.length > 1) {
        setValue('testValues', [currentValues[0]]);
      } else if (currentValues.length === 0) {
        setValue('testValues', [{ keyIdx: 0, key: '', note: null, typeId: undefined as any, unitId: null, enumListString: '', relativeUncertaintyPct: null, defaultCoverageFactorK: null }]);
      }
    } else if (watchStructureTypeId === 3) {
      if (currentValues.length < 2) {
        const first = currentValues[0] || { keyIdx: 0, key: '', note: '', typeId: undefined as any, unitId: null, enumListString: '', relativeUncertaintyPct: null, defaultCoverageFactorK: null };
        setValue('testValues', [
          first,
          { keyIdx: 1, key: '', note: '', typeId: first.typeId || (undefined as any), unitId: first.unitId || null, enumListString: '', relativeUncertaintyPct: null, defaultCoverageFactorK: null }
        ]);
      }
    }
  }, [watchStructureTypeId, setValue, getValues, isInitializing]);

  useEffect(() => {
    if (open) {
      setIsInitializing(true);
      Promise.all([
        unitsService.getAllUnits(),
        normsService.getAllNorms(),
        testsService.getAllValueTypes(),
        testsService.getAllTestStructureTypes()
      ]).then(([u, n, vt, st]) => {
        setUnits([...u].sort((a, b) => a.name.localeCompare(b.name)));
        setNorms(n);
        setValueTypes(vt);
        setStructureTypes(st);

        if (testData) {
          prevNormIdRef.current = testData.normId || null;
          const loadSopsPromise = testData.normId 
            ? sopsService.getSopsByNorm(testData.normId).then(setSops) 
            : Promise.resolve(setSops([]));

          loadSopsPromise.then(() => {
            const stId = testData.structureTypeId || 1;
            let tvs = testData.testValues && testData.testValues.length > 0
              ? testData.testValues.map((tv, idx) => ({
                  keyIdx: tv.keyIdx,
                  key: tv.key || '',
                  note: tv.note ?? null,
                  typeId: tv.typeId,
                  unitId: tv.unitId || null,
                  relativeUncertaintyPct: tv.relativeUncertaintyPct ?? null,
                  defaultCoverageFactorK: tv.defaultCoverageFactorK ?? null,
                  enumListString: tv.typeId === 4 && tv.enums ? tv.enums.map((e: any) => typeof e === 'string' ? e : e.name).join('\n') : ''
                }))
              : [{
                  keyIdx: 0,
                  key: '',
                  note: null,
                  typeId: undefined as any,
                  unitId: null,
                  relativeUncertaintyPct: null,
                  defaultCoverageFactorK: null,
                  enumListString: ''
                }];

            if (stId === 3 && tvs.length < 2) {
              tvs = [
                tvs[0],
                { keyIdx: 1, key: '', note: '' as string | null, typeId: tvs[0].typeId, unitId: tvs[0].unitId, enumListString: '', relativeUncertaintyPct: null, defaultCoverageFactorK: null }
              ];
            } else if ((stId === 1 || stId === 2) && tvs.length > 1) {
              tvs = [tvs[0]];
            }

            reset({
              id: testData.id,
              name: testData.name,
              code: testData.code,
              description: testData.description || '',
              structureTypeId: stId,
              isParam: testData.isParam,
              forEnvironmentalControl: testData.forEnvironmentalControl,
              forCertification: testData.forCertification,
              forCertifiedReference: testData.forCertifiedReference,
              normId: testData.normId || null,
              normRef: testData.normRef || '',
              sopId: testData.sopId || null,
              nrOrd: testData.nrOrd,
              enumListString: '',
              testValues: tvs
            });
            setIsInitializing(false);
          });
        } else {
          prevNormIdRef.current = null;
          setSops([]);
          reset({
            id: 0,
            name: '',
            code: '',
            description: '',
            typeId: undefined as any,
            structureTypeId: 1,
            isParam: false,
            forEnvironmentalControl: false,
            forCertification: false,
            relativeUncertaintyPct: null,
            defaultCoverageFactorK: null,
            forCertifiedReference: false,
            unitId: null,
            normId: null,
            normRef: '',
            sopId: null,
            nrOrd: 0,
            enumListString: '',
            testValues: [{ keyIdx: 0, key: '', note: null, typeId: undefined as any, unitId: null, enumListString: '', relativeUncertaintyPct: null, defaultCoverageFactorK: null }]
          });
          setIsInitializing(false);
        }
      });
    }
  }, [open, testData, reset]);

  useEffect(() => {
    if (isInitializing) return;
    const currentNormId = watchNormId ? Number(watchNormId) : null;
    if (currentNormId === prevNormIdRef.current) return;

    prevNormIdRef.current = currentNormId;

    if (!currentNormId || currentNormId === 0) {
      setValue('normRef', null);
      setValue('sopId', null);
      setSops([]);
    } else {
      setValue('normRef', null);
      setValue('sopId', null);
      sopsService.getSopsByNorm(currentNormId).then(setSops);
    }
  }, [watchNormId, setValue, isInitializing]);

  useEffect(() => {
    if (watchForCertification) {
      if (watchIsParam) {
        setValue('isParam', false);
      }
    }
  }, [watchForCertification, watchIsParam, setValue]);

  useEffect(() => {
    if (watchIsParam && watchForCertification) {
      setValue('forCertification', false);
    }
  }, [watchIsParam, watchForCertification, setValue]);

  const validateUniqueness = async (property: "Code"): Promise<boolean> => {
    const value = getValues(property.toLowerCase() as any);
    if (!value) return true;

    setIsValidating(true);
    try {
      const isUnique = await testsService.validateUniqueness(property, value, getValues('id'));
      const field = property.toLowerCase() as any;
      if (!isUnique) {
        setError(field, {
          type: 'manual',
          message: `${property} is already in use.`
        });
        return false;
      } else {
        clearErrors(field);
        return true;
      }
    } catch (err) {
      console.error(`Uniqueness check failed:`, err);
      return false;
    } finally {
      setIsValidating(false);
    }
  };

  const onSubmit = async (values: TestFormValues) => {
    const isCodeUnique = await validateUniqueness('Code');

    if (isCodeUnique) {
      const processedTestValues = values.testValues.map((tv, idx) => {
        let enums: string[] | null = null;
        if (Number(tv.typeId) === 4 && tv.enumListString) {
          const items = tv.enumListString.split(/[\n\r,;]+/).map(s => s.trim()).filter(s => s !== '');
          enums = Array.from(new Set(items));
        }
        return {
          ...tv,
          keyIdx: tv.keyIdx,
          key: values.structureTypeId === 3 ? (tv.key || '') : '',
          note: values.structureTypeId === 3 ? (tv.note || '') : null,
          enums,
          relativeUncertaintyPct: values.forCertification ? tv.relativeUncertaintyPct : null,
          defaultCoverageFactorK: values.forCertification ? tv.defaultCoverageFactorK : null
        };
      });

      const primaryTv = processedTestValues[0];
      const payload = {
        ...values,
        typeId: primaryTv?.typeId || 1,
        unitId: primaryTv?.unitId || null,
        relativeUncertaintyPct: primaryTv?.relativeUncertaintyPct ?? null,
        defaultCoverageFactorK: primaryTv?.defaultCoverageFactorK ?? null,
        enums: primaryTv?.enums || null,
        enumListString: primaryTv?.enumListString || null,
        testValues: processedTestValues
      };

      onSave(payload as unknown as TestDto);
    }
  };

  return (
    <Dialog open={open} onClose={onClose}>
      <DialogHeader>
        {testData?.id ? "Edit Test" : "Add Test"}
      </DialogHeader>
      <form onSubmit={handleSubmit(onSubmit)} className={styles.testEditForm}>
        <DialogContent>
          <div className="form-group">
            <label>Name</label>
            <input 
              {...register('name')} 
              className="form-control" 
              disabled={Boolean(testData?.isFormValidated)}
            />
            {errors.name && <span className="text-danger">{errors.name.message}</span>}
          </div>

          <div className="form-group">
            <label>Code</label>
            <input 
              {...register('code')} 
              className="form-control" 
              disabled={Boolean(testData?.isFormValidated)}
              onBlur={() => validateUniqueness('Code')}
            />
            {errors.code && <span className="text-danger">{errors.code.message}</span>}
          </div>

          <div className="form-group">
            <label>Description</label>
            <textarea 
              {...register('description')} 
              className="form-control" 
              rows={3}
            />
            {errors.description && <span className="text-danger">{errors.description.message}</span>}
          </div>

          <div className="form-group">
            <label>Value Structure</label>
            <select {...register('structureTypeId', { valueAsNumber: true })} className="form-control" disabled={Boolean(testData?.isFormValidated)}>
              {structureTypes.map(st => (
                <option key={st.id} value={st.id}>{st.name}</option>
              ))}
            </select>
            {errors.structureTypeId && <span className="text-danger">{errors.structureTypeId.message as string}</span>}
          </div>

          {/* Test Values section placed immediately above control labeled 'Norm' */}
          <div className={styles.testValuesSection}>
            {watchStructureTypeId === 3 && (
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '0.5rem' }}>
                <label style={{ fontWeight: 'bold' }}>Dictionary Items</label>
                <button 
                  type="button" 
                  className="action-button secondary" 
                  onClick={() => append({ keyIdx: fields.length, key: '', note: '', typeId: undefined as any, unitId: null, enumListString: '', relativeUncertaintyPct: null, defaultCoverageFactorK: null })}
                >
                  Add Item
                </button>
              </div>
            )}
            {errors.testValues && <span className="text-danger" style={{ display: 'block', marginBottom: '0.5rem' }}>{errors.testValues.message as string}</span>}

            {fields.map((field, index) => {
              const watchTvTypeId = watch(`testValues.${index}.typeId`);
              return (
                <div key={field.id} style={{ border: '1px solid #ccc', padding: '10px', borderRadius: '4px', marginBottom: '10px', background: '#f9f9f9' }}>
                  {watchStructureTypeId === 3 && (
                    <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '8px' }}>
                      <strong>Item #{index + 1}</strong>
                      {fields.length > 2 && (
                        <button type="button" className="action-button secondary" style={{ padding: '2px 8px', fontSize: '0.8rem' }} onClick={() => remove(index)}>
                          Remove
                        </button>
                      )}
                    </div>
                  )}

                  {watchStructureTypeId === 3 && (
                    <>
                      <div className="form-group">
                        <label>Note</label>
                        <input {...register(`testValues.${index}.note` as const)} className="form-control" placeholder="Description of value" maxLength={35} />
                        {errors.testValues?.[index]?.note && <span className="text-danger">{errors.testValues[index]?.note?.message as string}</span>}
                      </div>

                      <div className="form-group">
                        <label>Key</label>
                        <input {...register(`testValues.${index}.key` as const)} className="form-control" placeholder="e.g. density" maxLength={50} />
                        {errors.testValues?.[index]?.key && <span className="text-danger">{errors.testValues[index]?.key?.message as string}</span>}
                      </div>
                    </>
                  )}

                  <div className="form-group">
                    <label>Type</label>
                    <select 
                      {...register(`testValues.${index}.typeId` as const, { valueAsNumber: true })} 
                      value={(() => {
                        const val = watch(`testValues.${index}.typeId`);
                        return val != null && !Number.isNaN(val) ? val : '';
                      })()}
                      className="form-control" 
                      disabled={Boolean(testData?.isFormValidated)}
                    >
                      <option value="">-- Select Value Type --</option>
                      {valueTypes.map(vt => (
                        <option key={vt.id} value={vt.id}>{vt.name}</option>
                      ))}
                    </select>
                    {errors.testValues?.[index]?.typeId && <span className="text-danger">{errors.testValues[index]?.typeId?.message as string}</span>}
                  </div>

                  {Number(watchTvTypeId) === 4 && (
                    <div className="form-group">
                      <label>Enum List</label>
                      <textarea 
                        {...register(`testValues.${index}.enumListString` as const)} 
                        className="form-control" 
                        rows={5} 
                        disabled={Boolean(testData?.isFormValidated)}
                        placeholder="Item 1&#10;Item 2"
                      />
                      <small className="form-text text-muted">Introduce a list of items separated by new line, comma (,) or semicolon (;).</small>
                      {errors.testValues?.[index]?.enumListString && <span className="text-danger">{errors.testValues[index]?.enumListString?.message as string}</span>}
                    </div>
                  )}

                  <div className="form-group">
                    <label>Unit</label>
                    <select 
                      {...register(`testValues.${index}.unitId` as const, { valueAsNumber: true })} 
                      value={(() => {
                        const val = watch(`testValues.${index}.unitId`);
                        return val != null && !Number.isNaN(val) ? val : '';
                      })()}
                      className="form-control"
                    >
                      <option value="">None</option>
                      {units.map(u => (
                        <option key={u.id} value={u.id}>{u.name}</option>
                      ))}
                    </select>
                  </div>

                  {watchForCertification && (
                    <>
                      <div className="form-group">
                        <label>Relative Uncertainty (%)</label>
                        <input 
                          type="number" 
                          step="0.01" 
                          {...register(`testValues.${index}.relativeUncertaintyPct` as const, { valueAsNumber: true })} 
                          className="form-control" 
                        />
                      </div>

                      <div className="form-group">
                        <label>Default Coverage Factor (k)</label>
                        <input 
                          type="number" 
                          step="0.01" 
                          {...register(`testValues.${index}.defaultCoverageFactorK` as const, { valueAsNumber: true })} 
                          className="form-control" 
                        />
                      </div>
                    </>
                  )}
                </div>
              );
            })}
          </div>

          {!watchForCertification && !watchForEnvironmentalControl && !watchForCertifiedReference && (
            <div className={`form-group ${styles.checkboxGroup}`}>
              <input type="checkbox" id="is_param" {...register('isParam')} disabled={Boolean(testData?.isFormValidated)} />
              <label htmlFor="is_param">Is Parameter</label>
            </div>
          )}

          {!watchForCertification && !watchForCertifiedReference && (
            <div className={`form-group ${styles.checkboxGroup}`}>
              <input type="checkbox" id="for_environmental_control" {...register('forEnvironmentalControl')} />
              <label htmlFor="for_environmental_control">For Environmental Control</label>
            </div>
          )}

          {!watchIsParam && !watchForEnvironmentalControl && (
            <div className={`form-group ${styles.checkboxGroup}`}>
              <input type="checkbox" id="for_certification" {...register('forCertification')} />
              <label htmlFor="for_certification">For Certification</label>
            </div>
          )}

          {(watchStructureTypeId === 1 || watchStructureTypeId === 3) && !watchIsParam && !watchForEnvironmentalControl && (
            <div className={`form-group ${styles.checkboxGroup}`}>
              <input type="checkbox" id="for_certified_reference" {...register('forCertifiedReference')} />
              <label htmlFor="for_certified_reference">For Certified Reference</label>
            </div>
          )}

          <div className="form-group">
            <label>Norm</label>
            <select {...register('normId', { valueAsNumber: true })} className="form-control">
              <option value="">None</option>
              {norms.map(n => (
                <option key={n.id} value={n.id}>{n.name}</option>
              ))}
            </select>
          </div>

          {Number(watchNormId) > 0 && (
            <div className="form-group">
              <label>Norm Ref</label>
              <input {...register('normRef')} className="form-control" />
              {errors.normRef && <span className="text-danger">{errors.normRef.message as string}</span>}
            </div>
          )}

          <div className="form-group">
            <label>SOP</label>
            <select {...register('sopId', { valueAsNumber: true })} className="form-control" disabled={!watchNormId || Number(watchNormId) === 0}>
              <option value="">None</option>
              {sops.map(s => (
                <option key={s.id} value={s.id}>{s.docCode} - {s.title}</option>
              ))}
            </select>
          </div>

          <div className="form-group">
            <label>Order</label>
            <input type="number" {...register('nrOrd', { valueAsNumber: true })} className="form-control" />
          </div>
        </DialogContent>
        <DialogFooter>
          <button type="submit" className="action-button primary" disabled={isValidating}>Save</button>
          <button type="button" className="action-button secondary" onClick={onClose}>Cancel</button>
        </DialogFooter>
      </form>
    </Dialog>
  );
};

export default TestDialog;
