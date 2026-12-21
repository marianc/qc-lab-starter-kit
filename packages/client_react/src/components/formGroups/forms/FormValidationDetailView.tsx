import React, { useState, useEffect, useMemo } from 'react';
import { 
  DetailView, 
  DetailViewHeader, 
  DetailViewContent 
} from '../../common/ui';
import ArrayItemDialog from '../../common/ArrayItemDialog';
import type { TestDto, FormParamValueEnumDto } from '@/types/test';
import { isArrayTest, getTestTypeId, getTestTypeName, getTestEnums, formatTestDisplayName, formatTestCode, getTestValueTypeName } from '@/types/test';
import type { FormDetailDto, FormParamValueDto } from '@/types/form';
import type { FormEvalDto } from '@/types/formEval';
import testsService from '@/services/testsService';
import formsService from '@/services/formsService';
import formEvalsService from '@/services/formEvalsService';
import { getEnumItems } from '@/lib/utils';

interface FormValidationDetailViewProps {
  formId: number;
  evalId?: number | null;
  onClose: () => void;
  breadcrumbs?: string[];
  allTests: TestDto[];
  form?: FormDetailDto | null;
  formParamValues?: FormParamValueDto[];
}

const FormValidationDetailView: React.FC<FormValidationDetailViewProps> = ({
  formId,
  evalId,
  onClose,
  breadcrumbs = [],
  allTests: initialAllTests,
  form: initialForm,
  formParamValues: initialFormParamValues
}) => {
  const [evalData, setEvalData] = useState<FormEvalDto | null>(null);
  const [formData, setFormData] = useState<Record<string, any>>({});
  const [expectedValues, setExpectedValues] = useState<Record<string, any>>({});
  const [allFormParamValues, setAllFormParamValues] = useState<FormParamValueDto[]>(initialFormParamValues || []);
  const [allTests, setAllTests] = useState<TestDto[]>(initialAllTests);
  const [formName, setFormName] = useState("");
  const [allFormParamValueEnums, setAllFormParamValueEnums] = useState<FormParamValueEnumDto[]>([]);

  const [showArrayItemDialog, setShowArrayItemDialog] = useState(false);
  const [groupedParamsForDialog, setGroupedParamsForDialog] = useState<FormParamValueDto[]>([]);
  const [editingArrayIndex, setEditingArrayIndex] = useState(-1);
  const [initialArrayItemValue, setInitialArrayItemValue] = useState<Record<string, any>>({});
  const [isEditingExpected, setIsEditingExpected] = useState(false);

  const inputParams = useMemo(() => allFormParamValues.filter(p => !p.isCalculated), [allFormParamValues]);
  const calculatedParams = useMemo(() => allFormParamValues.filter(p => p.isCalculated), [allFormParamValues]);

  const scalarInputParams = useMemo(() => inputParams.filter(p => p.structureTypeId !== 2), [inputParams]);

  const standaloneArrayParams = useMemo(() => inputParams.filter(p => p.structureTypeId === 2 && !p.codeRelatedArrays), [inputParams]);
  const groupedArrayParams = useMemo(() => {
    const groups: Record<string, FormParamValueDto[]> = {};
    inputParams.filter(p => p.structureTypeId === 2 && p.codeRelatedArrays).forEach(p => {
      const key = p.codeRelatedArrays!;
      if (!groups[key]) groups[key] = [];
      groups[key].push(p);
    });
    return groups;
  }, [inputParams]);

  const scalarCalculatedParams = useMemo(() => calculatedParams.filter(p => p.structureTypeId !== 2), [calculatedParams]);

  const standaloneArrayCalculatedParams = useMemo(() => calculatedParams.filter(p => p.structureTypeId === 2 && !p.codeRelatedArrays), [calculatedParams]);
  const groupedArrayCalculatedParams = useMemo(() => {
    const groups: Record<string, FormParamValueDto[]> = {};
    calculatedParams.filter(p => p.structureTypeId === 2 && p.codeRelatedArrays).forEach(p => {
      const key = p.codeRelatedArrays!;
      if (!groups[key]) groups[key] = [];
      groups[key].push(p);
    });
    return groups;
  }, [calculatedParams]);

  const loadInitialData = async () => {
    let tests = initialAllTests;
    if (!tests || tests.length === 0) {
      tests = await testsService.getAllTests();
      setAllTests(tests);
    }

    if (initialForm) {
      setFormName(initialForm.name);
    } else {
      const f = await formsService.getForm(formId);
      setFormName(f.name);
    }

    let params = initialFormParamValues;
    if (!params) {
      params = await formsService.getFormParamValues(formId);
      setAllFormParamValues(params);
    }

    const enums = tests
      .filter(t => getTestTypeId(t) === 4 && getTestEnums(t))
      .flatMap(t => getEnumItems(getTestEnums(t)!).map(e => ({ ...e, testId: t.id })));
    setAllFormParamValueEnums(enums);

    if (evalId && evalId > 0) {
      const e = await formEvalsService.getFormEval(evalId);
      setEvalData(e);
      processEvalData(e, params!);
    } else {
      setEvalData({ id: 0, formId, description: "" } as any);
      const initialFData: Record<string, any> = {};
      const initialEData: Record<string, any> = {};
      params!.forEach(p => {
        const test = tests.find(t => t.id === p.testId);
        if (!p.isCalculated) {
          if (test?.structureTypeId === 3) {
            if (!initialFData[p.code]) initialFData[p.code] = {};
            const tv = test.testValues?.find(v => v.keyIdx === p.keyIdx);
            const dictKey = tv?.key || `k${p.keyIdx}`;
            initialFData[p.code][dictKey] = null;
          } else if (p.structureTypeId === 2) {
            initialFData[p.code] = [];
          } else {
            initialFData[p.code] = null;
          }
        } else {
          if (test?.structureTypeId === 3) {
            if (!initialEData[p.code]) initialEData[p.code] = {};
            const tv = test.testValues?.find(v => v.keyIdx === p.keyIdx);
            const dictKey = tv?.key || `k${p.keyIdx}`;
            initialEData[p.code][dictKey] = null;
          } else if (p.structureTypeId === 2) {
            initialEData[p.code] = [];
          } else {
            initialEData[p.code] = null;
          }
        }
      });
      setFormData(initialFData);
      setExpectedValues(initialEData);
    }
  };

  useEffect(() => {
    loadInitialData();
  }, [formId, evalId]);

  const processEvalData = (e: FormEvalDto, params: FormParamValueDto[]) => {
    const fData: Record<string, any> = {};
    const eData: Record<string, any> = {};

    if (e.measurementData) {
      Object.entries(e.measurementData).forEach(([key, val]) => {
        fData[key] = val;
      });
    }

    if (e.expectedResults) {
      Object.entries(e.expectedResults).forEach(([key, val]) => {
        if (val) eData[key] = val.value;
      });
    }

    params.forEach(p => {
      const test = allTests.find(t => t.id === p.testId);
      if (!p.isCalculated && test?.structureTypeId === 3 && !fData[p.code]) fData[p.code] = {};
      if (p.isCalculated && test?.structureTypeId === 3 && !eData[p.code]) eData[p.code] = {};
      if (!p.isCalculated && p.structureTypeId === 2 && !fData[p.code]) fData[p.code] = [];
      if (p.isCalculated && p.structureTypeId === 2 && !eData[p.code]) eData[p.code] = [];
    });

    setFormData(fData);
    setExpectedValues(eData);
  };

  const getTestName = (testId: number, keyIdx: number = 0) => {
    const test = allTests.find(t => t.id === testId);
    if (!test) return "-";
    const paramSuffix = !test.isParam ? "!" : "";
    const displayName = formatTestDisplayName(test, keyIdx);
    const codeStr = formatTestCode(test, keyIdx);
    const typeName = getTestValueTypeName(test, keyIdx);
    return `${displayName}${paramSuffix} (${codeStr}, ${typeName})`;
  };

  const handleFormChange = (code: string, val: any) => {
    setFormData(prev => ({ ...prev, [code]: val }));
  };

  const handleExpectedChange = (code: string, val: any) => {
    setExpectedValues(prev => ({ ...prev, [code]: val }));
  };

  const getParamEnums = (param: FormParamValueDto) => {
    const test = allTests.find(t => t.id === param.testId);
    const tv = test?.testValues?.find(v => v.keyIdx === (param.keyIdx ?? 0)) || test?.testValues?.[param.keyIdx ?? 0] || test?.testValues?.[0];
    return getEnumItems(tv?.enums);
  };

  const renderScalarInputParam = (param: FormParamValueDto, isExpected: boolean) => {
    const test = allTests.find(t => t.id === param.testId);
    const isDict = test?.structureTypeId === 3;
    const tv = isDict ? test.testValues?.find(v => v.keyIdx === param.keyIdx) : null;
    const dictKey = tv?.key || (isDict ? `k${param.keyIdx}` : null);
    
    const code = param.code;
    const label = getTestName(param.testId, param.keyIdx ?? 0);
    const fieldId = isDict 
      ? `${isExpected ? 'expected_' : ''}${code}_${dictKey}` 
      : `${isExpected ? 'expected_' : ''}${code}`;

    const currentContainer = isExpected ? expectedValues : formData;
    const val = isDict 
      ? (currentContainer[code] || {})[dictKey!] 
      : currentContainer[code];

    const handleChange = (newVal: any) => {
      const setter = isExpected ? setExpectedValues : setFormData;
      if (isDict) {
        setter(prev => ({
          ...prev,
          [code]: {
            ...(prev[code] || {}),
            [dictKey!]: newVal
          }
        }));
      } else {
        setter(prev => ({
          ...prev,
          [code]: newVal
        }));
      }
    };

    const typeId = isDict ? (tv?.typeId ?? param.typeId) : param.typeId;

    return (
      <div key={`${param.testId}-${param.keyIdx ?? 0}`} className="form-group">
        <label htmlFor={fieldId}>{label}{isExpected ? ' (Expected Value)' : ''}:</label>
        {typeId === 1 || typeId === 2 ? (
          <input 
            type="number" 
            id={fieldId} 
            className="form-control"
            value={val ?? ""}
            onChange={e => handleChange(e.target.value)}
          />
        ) : typeId === 3 ? (
          <select 
            id={fieldId} 
            className="form-control"
            value={val ?? ""}
            onChange={e => handleChange(e.target.value)}
          >
            <option value="">-- No Selection --</option>
            <option value="1">Yes</option>
            <option value="0">No</option>
          </select>
        ) : typeId === 4 ? (
          <select 
            id={fieldId} 
            className="form-control"
            value={val ?? ""}
            onChange={e => handleChange(e.target.value)}
          >
            <option value="">-- Select --</option>
            {getParamEnums(param).map(enumItem => (
              <option key={enumItem.value} value={enumItem.value}>{enumItem.name}</option>
            ))}
          </select>
        ) : null}
      </div>
    );
  };

  const getDisplayValue = (param: FormParamValueDto, val: any) => {
    if (val === null || val === undefined || val === "") return "";
    if (param.typeId === 3) {
      return (val === 1 || val === "1" || String(val).toLowerCase() === "true") ? "Yes" : "No";
    }
    if (param.typeId === 4) {
      const enums = getParamEnums(param);
      return enums.find(e => String(e.value) === String(val))?.name ?? String(val);
    }
    return String(val);
  };

  const openArrayItemDialog = (param: FormParamValueDto, expected = false) => {
    setIsEditingExpected(expected);
    setEditingArrayIndex(-1);
    setInitialArrayItemValue({});
    const paramsList = expected ? calculatedParams : inputParams;

    if (param.codeRelatedArrays) {
      setGroupedParamsForDialog(paramsList.filter(p => p.structureTypeId === 2 && p.codeRelatedArrays === param.codeRelatedArrays));
    } else {
      setGroupedParamsForDialog([param]);
    }
    setShowArrayItemDialog(true);
  };

  const editArrayItem = (param: FormParamValueDto, idx: number, expected = false) => {
    setIsEditingExpected(expected);
    setEditingArrayIndex(idx);
    const paramsList = expected ? calculatedParams : inputParams;
    const initial: Record<string, any> = {};

    let group: FormParamValueDto[];
    if (param.codeRelatedArrays) {
      group = paramsList.filter(p => p.structureTypeId === 2 && p.codeRelatedArrays === param.codeRelatedArrays);
    } else {
      group = [param];
    }

    const sourceDict = expected ? expectedValues : formData;
    group.forEach(p => {
      const list = sourceDict[p.code] || [];
      initial[p.code] = list[idx];
    });

    setGroupedParamsForDialog(group);
    setInitialArrayItemValue(initial);
    setShowArrayItemDialog(true);
  };

  const handleArrayItemSave = (itemValues: Record<string, any>) => {
    const targetSetter = isEditingExpected ? setExpectedValues : setFormData;
    
    targetSetter(prev => {
      const next = { ...prev };
      groupedParamsForDialog.forEach(p => {
        const list = [...(next[p.code] || [])];
        if (editingArrayIndex === -1) {
          list.push(itemValues[p.code]);
        } else {
          list[editingArrayIndex] = itemValues[p.code];
        }
        next[p.code] = list;
      });
      return next;
    });

    setShowArrayItemDialog(false);
  };

  const deleteArrayItem = (param: FormParamValueDto, idx: number, expected = false) => {
    const targetSetter = expected ? setExpectedValues : setFormData;
    const paramsList = expected ? calculatedParams : inputParams;
    
    let group: FormParamValueDto[];
    if (param.codeRelatedArrays) {
      group = paramsList.filter(p => p.structureTypeId === 2 && p.codeRelatedArrays === param.codeRelatedArrays);
    } else {
      group = [param];
    }

    targetSetter(prev => {
      const next = { ...prev };
      group.forEach(p => {
        const list = [...(next[p.code] || [])];
        if (idx < list.length) list.splice(idx, 1);
        next[p.code] = list;
      });
      return next;
    });
  };

  const handleSave = async () => {
    if (!evalData) return;

    let currentEvalId = evalData.id;
    if (currentEvalId === 0) {
      const res = await formEvalsService.createFormEval({
        formId,
        description: evalData.description
      });
      currentEvalId = res.id;
    }

    const cleanNumeric = (val: any) => {
      if (val === null || val === undefined) return null;
      if (Array.isArray(val)) return val.map(v => v === null ? null : Number(v));
      if (typeof val === 'object') {
        const cleaned: Record<string, any> = {};
        Object.entries(val).forEach(([k, v]) => {
          cleaned[k] = v === null || v === undefined || v === "" ? null : Number(v);
        });
        return cleaned;
      }
      return val === "" ? null : Number(val);
    };

    const measurementData: Record<string, any> = {};
    inputParams.forEach(p => {
      const test = allTests.find(t => t.id === p.testId);
      if (test?.structureTypeId === 3) {
        if (!measurementData[p.code]) {
          measurementData[p.code] = {};
        }
        const tv = test.testValues?.find(v => v.keyIdx === p.keyIdx);
        const dictKey = tv?.key || `k${p.keyIdx}`;
        if (formData[p.code] && formData[p.code][dictKey] !== undefined) {
          measurementData[p.code][dictKey] = cleanNumeric(formData[p.code][dictKey]);
        }
      } else {
        measurementData[p.code] = cleanNumeric(formData[p.code]);
      }
    });

    const expectedResults: Record<string, any> = {};
    calculatedParams.forEach(p => {
      const test = allTests.find(t => t.id === p.testId);
      if (test?.structureTypeId === 3) {
        if (!expectedResults[p.code]) {
          expectedResults[p.code] = {};
        }
        const tv = test.testValues?.find(v => v.keyIdx === p.keyIdx);
        const dictKey = tv?.key || `k${p.keyIdx}`;
        if (expectedValues[p.code] && expectedValues[p.code][dictKey] !== undefined) {
          expectedResults[p.code][dictKey] = cleanNumeric(expectedValues[p.code][dictKey]);
        }
      } else {
        expectedResults[p.code] = cleanNumeric(expectedValues[p.code]);
      }
    });

    await formEvalsService.updateFormEval(currentEvalId, {
      description: evalData.description,
      measurementData,
      expectedResults
    });

    onClose();
  };

  const handleDeleteEval = async () => {
    if (evalId && evalId > 0) {
      await formEvalsService.deleteFormEval(evalId);
      onClose();
    }
  };

  if (!evalData) return <div>Loading...</div>;

  return (
    <DetailView>
      <DetailViewHeader 
        title={`Validation Data (${evalId && evalId > 0 ? evalId : "New"}): ${formName}`} 
        onBack={onClose} 
        breadcrumbs={breadcrumbs} 
      />
      <DetailViewContent>
        <div className="page-container">
          <div className="form-group">
            <label htmlFor="description">Description (Test Case Name):</label>
            <input 
              id="description" 
              type="text" 
              className="form-control" 
              placeholder="e.g. Test Case 1"
              value={evalData.description || ""}
              onChange={e => setEvalData({...evalData, description: e.target.value})}
            />
          </div>

          <h2>Input Data (Non-Calculated)</h2>
          {scalarInputParams.map(param => renderScalarInputParam(param, false))}

          {standaloneArrayParams.map(param => (
            <div key={`${param.testId}-${param.keyIdx ?? 0}`} className="form-group">
              <p>Array parameter: {getTestName(param.testId, param.keyIdx ?? 0)}</p>
              <button onClick={() => openArrayItemDialog(param)} className="action-button primary small-button">+</button>
              <table className="data-table">
                <tbody>
                  {(formData[param.code] || []).map((val: any, idx: number) => (
                    <tr key={idx}>
                      <td>{getDisplayValue(param, val)}</td>
                      <td>
                        <button onClick={() => editArrayItem(param, idx)} className="action-button edit-button small-button">Edit</button>
                        <button onClick={() => deleteArrayItem(param, idx)} className="action-button delete-button small-button">Delete</button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ))}

          {Object.entries(groupedArrayParams).map(([groupKey, groupParams]) => (
            <div key={groupKey} className="form-group">
              <p>Array parameter group: {groupKey}</p>
              <button onClick={() => openArrayItemDialog(groupParams[0])} className="action-button primary small-button">+</button>
              <table className="data-table">
                <thead>
                  <tr>
                    {groupParams.map(p => <th key={`${p.testId}-${p.keyIdx ?? 0}`}>{getTestName(p.testId, p.keyIdx ?? 0)}</th>)}
                    <th>Actions</th>
                  </tr>
                </thead>
                <tbody>
                  {(formData[groupParams[0].code] || []).map((_: any, idx: number) => (
                    <tr key={idx}>
                      {groupParams.map(p => (
                        <td key={`${p.testId}-${p.keyIdx ?? 0}`}>{getDisplayValue(p, (formData[p.code] || [])[idx])}</td>
                      ))}
                      <td>
                        <button onClick={() => editArrayItem(groupParams[0], idx)} className="action-button edit-button small-button">Edit</button>
                        <button onClick={() => deleteArrayItem(groupParams[0], idx)} className="action-button delete-button small-button">Delete</button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ))}

          <h2>Expected Results (Calculated)</h2>
          {scalarCalculatedParams.map(param => renderScalarInputParam(param, true))}

          {standaloneArrayCalculatedParams.map(param => (
            <div key={`${param.testId}-${param.keyIdx ?? 0}`} className="form-group">
              <p>Array parameter expected results: {getTestName(param.testId, param.keyIdx ?? 0)}</p>
              <button onClick={() => openArrayItemDialog(param, true)} className="action-button primary small-button">+</button>
              <table className="data-table">
                <tbody>
                  {(expectedValues[param.code] || []).map((val: any, idx: number) => (
                    <tr key={idx}>
                      <td>{getDisplayValue(param, val)}</td>
                      <td>
                        <button onClick={() => editArrayItem(param, idx, true)} className="action-button edit-button small-button">Edit</button>
                        <button onClick={() => deleteArrayItem(param, idx, true)} className="action-button delete-button small-button">Delete</button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ))}

          {Object.entries(groupedArrayCalculatedParams).map(([groupKey, groupParams]) => (
            <div key={groupKey} className="form-group">
              <p>Array parameter group expected results: {groupKey}</p>
              <button onClick={() => openArrayItemDialog(groupParams[0], true)} className="action-button primary small-button">+</button>
              <table className="data-table">
                <thead>
                  <tr>
                    {groupParams.map(p => <th key={`${p.testId}-${p.keyIdx ?? 0}`}>{getTestName(p.testId, p.keyIdx ?? 0)}</th>)}
                    <th>Actions</th>
                  </tr>
                </thead>
                <tbody>
                  {(expectedValues[groupParams[0].code] || []).map((_: any, idx: number) => (
                    <tr key={idx}>
                      {groupParams.map(p => (
                        <td key={`${p.testId}-${p.keyIdx ?? 0}`}>{getDisplayValue(p, (expectedValues[p.code] || [])[idx])}</td>
                      ))}
                      <td>
                        <button onClick={() => editArrayItem(groupParams[0], idx, true)} className="action-button edit-button small-button">Edit</button>
                        <button onClick={() => deleteArrayItem(groupParams[0], idx, true)} className="action-button delete-button small-button">Delete</button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ))}

          <div style={{ display: 'flex', gap: '10px', marginTop: '20px' }}>
            <button onClick={handleSave} className="action-button primary">Save and Calculate</button>
            {evalData.id > 0 && (
              <button onClick={handleDeleteEval} className="action-button delete-button">Delete Test Case</button>
            )}
            <button onClick={onClose} className="action-button secondary">Cancel</button>
          </div>
        </div>
      </DetailViewContent>

      {showArrayItemDialog && (
        <ArrayItemDialog
          open={showArrayItemDialog}
          groupedParams={groupedParamsForDialog}
          initialValues={initialArrayItemValue}
          allFormParamValueEnums={allFormParamValueEnums}
          isEditing={editingArrayIndex !== -1}
          onSave={handleArrayItemSave}
          onClose={() => setShowArrayItemDialog(false)}
        />
      )}
    </DetailView>
  );
};

export default FormValidationDetailView;
