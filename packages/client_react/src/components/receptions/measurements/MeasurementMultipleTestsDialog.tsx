import React, { useEffect, useState, useMemo } from 'react';
import { 
  Dialog, 
  DialogHeader, 
  DialogContent, 
  DialogFooter 
} from '@/components/common/ui';
import styles from './MeasurementMultipleTestsDialog.module.css';
import type { MeasurementTestDto } from '@/types/measurement';
import type { TestDto } from '@/types/test';
import { isArrayTest, getTestTypeId, getTestUnitName, getTestEnums, getTestValueTypeId, getTestValueEnums, getFirstTestValue, formatTestNameWithUnit } from '@/types/test';
import { getEnumItems } from '@/lib/utils';

interface Props {
  open: boolean;
  applicableTests: { id: number; keyIdx: number; name: string }[];
  allTests: TestDto[];
  existingTests?: MeasurementTestDto[];
  onSave: (tests: MeasurementTestDto[]) => void;
  onClose: () => void;
  isEditMode?: boolean;
}

interface TestValueState {
  scalarValue: string;
  arrayValues: (number | string)[];
  newArrayInput: string;
  editingArrayIndex: number | null;
  draggedIndex: number | null;
}

const MeasurementMultipleTestsDialog: React.FC<Props> = ({
  open,
  applicableTests,
  allTests,
  existingTests = [],
  onSave,
  onClose,
  isEditMode = false
}) => {
  // Sort tests ascending by nrOrd
  const sortedApplicableTests = useMemo(() => {
    return [...applicableTests]
      .map(at => {
        const fullTest = allTests.find(t => t.id === at.id);
        const keyIdx = at.keyIdx ?? 0;
        return {
          id: at.id,
          keyIdx,
          name: at.name,
          fullTest,
          nrOrd: fullTest?.nrOrd ?? 0
        };
      })
      .sort((a, b) => a.nrOrd - b.nrOrd);
  }, [applicableTests, allTests]);

  const [testStates, setTestStates] = useState<Record<string, TestValueState>>({});
  const [activeDragTestKey, setActiveDragTestKey] = useState<string | null>(null);

  // Initialize state only when dialog opens
  useEffect(() => {
    if (!open) return;

    const initialStates: Record<string, TestValueState> = {};

    sortedApplicableTests.forEach(({ id, keyIdx, fullTest }) => {
      const testKey = `${id}_${keyIdx}`;
      const existing = existingTests.find(et => et.testId === id && (et.keyIdx ?? 0) === keyIdx);
      const isArray = fullTest ? isArrayTest(fullTest) : false;

      let scalarValue = '';
      let arrayValues: (number | string)[] = [];

      if (existing && existing.value !== null && existing.value !== undefined) {
        if (isArray) {
          const raw = Array.isArray(existing.value) ? existing.value : [existing.value];
          arrayValues = raw.map(v => {
            const tid = getTestValueTypeId(fullTest, keyIdx);
            if (tid === 1 || tid === 2 || tid === 3 || tid === 4) {
              const num = parseFloat(v);
              return isNaN(num) ? v : num;
            }
            return v;
          });
        } else {
          scalarValue = existing.value.toString();
        }
      }

      initialStates[testKey] = {
        scalarValue,
        arrayValues,
        newArrayInput: '',
        editingArrayIndex: null,
        draggedIndex: null
      };
    });

    setTestStates(initialStates);
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);

  const handleScalarChange = (testKey: string, val: string) => {
    setTestStates(prev => ({
      ...prev,
      [testKey]: {
        ...(prev[testKey] || {
          scalarValue: '',
          arrayValues: [],
          newArrayInput: '',
          editingArrayIndex: null,
          draggedIndex: null
        }),
        scalarValue: val
      }
    }));
  };

  const handleNewArrayInputChange = (testKey: string, val: string) => {
    setTestStates(prev => ({
      ...prev,
      [testKey]: {
        ...(prev[testKey] || {
          scalarValue: '',
          arrayValues: [],
          newArrayInput: '',
          editingArrayIndex: null,
          draggedIndex: null
        }),
        newArrayInput: val
      }
    }));
  };

  const addOrUpdateArrayItem = (testKey: string, fullTest?: TestDto, keyIdx: number = 0) => {
    const state = testStates[testKey];
    if (!state || state.newArrayInput.toString().trim() === '') return;

    let finalVal: any = state.newArrayInput;
    if (fullTest) {
      const tid = getTestValueTypeId(fullTest, keyIdx);
      if (tid === 1 || tid === 2) {
        const num = parseFloat(state.newArrayInput);
        if (!isNaN(num)) finalVal = num;
      } else if (tid === 3 || tid === 4) {
        const num = parseInt(state.newArrayInput);
        if (!isNaN(num)) finalVal = num;
      }
    }

    const newArr = [...state.arrayValues];
    if (state.editingArrayIndex !== null) {
      newArr[state.editingArrayIndex] = finalVal;
    } else {
      newArr.push(finalVal);
    }

    setTestStates(prev => ({
      ...prev,
      [testKey]: {
        ...prev[testKey],
        arrayValues: newArr,
        newArrayInput: '',
        editingArrayIndex: null
      }
    }));
  };

  const editArrayItem = (testKey: string, index: number) => {
    const state = testStates[testKey];
    if (!state) return;

    setTestStates(prev => ({
      ...prev,
      [testKey]: {
        ...prev[testKey],
        editingArrayIndex: index,
        newArrayInput: String(state.arrayValues[index] ?? '')
      }
    }));
  };

  const cancelEditArrayItem = (testKey: string) => {
    setTestStates(prev => ({
      ...prev,
      [testKey]: {
        ...prev[testKey],
        editingArrayIndex: null,
        newArrayInput: ''
      }
    }));
  };

  const removeArrayItem = (testKey: string, index: number) => {
    const state = testStates[testKey];
    if (!state) return;

    const newArr = state.arrayValues.filter((_, i) => i !== index);
    setTestStates(prev => ({
      ...prev,
      [testKey]: {
        ...prev[testKey],
        arrayValues: newArr,
        editingArrayIndex: state.editingArrayIndex === index ? null : state.editingArrayIndex,
        newArrayInput: state.editingArrayIndex === index ? '' : state.newArrayInput
      }
    }));
  };

  // Drag-and-drop array reordering
  const handleDragStart = (testKey: string, index: number) => {
    if (activeDragTestKey !== testKey) return;
    setTestStates(prev => ({
      ...prev,
      [testKey]: {
        ...prev[testKey],
        draggedIndex: index
      }
    }));
  };

  const handleDragEnter = (testKey: string, index: number) => {
    const state = testStates[testKey];
    if (!state || state.draggedIndex === null || state.draggedIndex === index) return;

    const newArr = [...state.arrayValues];
    const draggedItem = newArr[state.draggedIndex];
    newArr.splice(state.draggedIndex, 1);
    newArr.splice(index, 0, draggedItem);

    setTestStates(prev => ({
      ...prev,
      [testKey]: {
        ...prev[testKey],
        arrayValues: newArr,
        draggedIndex: index
      }
    }));
  };

  const handleDragEnd = (testKey: string) => {
    setTestStates(prev => ({
      ...prev,
      [testKey]: {
        ...prev[testKey],
        draggedIndex: null
      }
    }));
    setActiveDragTestKey(null);
  };

  const getDisplayValue = (fullTest: TestDto | undefined, keyIdx: number, val: any) => {
    if (!fullTest) return val?.toString() || '';
    const tid = getTestValueTypeId(fullTest, keyIdx);
    if (tid === 3) {
      return val === 1 || val === true || val.toString() === '1' ? 'Yes' : 'No';
    }
    const enums = getTestValueEnums(fullTest, keyIdx);
    if (tid === 4 && enums) {
      const entry = getEnumItems(enums).find(e => e.value.toString() === val.toString());
      return entry ? entry.name : val.toString();
    }
    return val?.toString() || '';
  };

  const renderControl = (
    fullTest: TestDto | undefined,
    keyIdx: number,
    value: string,
    onChange: (val: string) => void,
    placeholder: string = '-- Select --'
  ) => {
    if (!fullTest) return <input type="text" className="form-control" disabled />;

    const tid = getTestValueTypeId(fullTest, keyIdx);

    switch (tid) {
      case 1: // Integer
        return (
          <input 
            type="number" 
            step="1" 
            value={value} 
            onChange={e => onChange(e.target.value)} 
            className="form-control" 
          />
        );
      case 2: // Real
        return (
          <input 
            type="number" 
            step="any" 
            value={value} 
            onChange={e => onChange(e.target.value)} 
            className="form-control" 
          />
        );
      case 3: // Boolean
        return (
          <select 
            value={value} 
            onChange={e => onChange(e.target.value)} 
            className="form-control"
          >
            <option value="">{placeholder}</option>
            <option value="1">Yes</option>
            <option value="0">No</option>
          </select>
        );
      case 4: // Enum
        return (
          <select 
            value={value} 
            onChange={e => onChange(e.target.value)} 
            className="form-control"
          >
            <option value="">{placeholder}</option>
            {getEnumItems(getTestValueEnums(fullTest, keyIdx))?.map(e => (
              <option key={e.value} value={e.value}>{e.name}</option>
            ))}
          </select>
        );
      default:
        return (
          <input 
            type="text" 
            value={value} 
            onChange={e => onChange(e.target.value)} 
            className="form-control" 
          />
        );
    }
  };

  const getDisplayLabel = (name: string, fullTest: TestDto | undefined, keyIdx: number) => {
    if (!fullTest) {
      const replaced = name.replace(/\s*\([^)]+\)$/, ' [-]');
      return replaced !== name ? replaced : `${name} [-]`;
    }
    return formatTestNameWithUnit(fullTest, keyIdx, name);
  };

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();

    const resultsToSave: MeasurementTestDto[] = [];

    sortedApplicableTests.forEach(({ id, keyIdx, fullTest }) => {
      const testKey = `${id}_${keyIdx}`;
      const state = testStates[testKey];
      if (!state) return;

      const isArray = fullTest ? isArrayTest(fullTest) : false;
      const existing = existingTests.find(et => et.testId === id && (et.keyIdx ?? 0) === keyIdx);
      const note = existing?.note || null;

      if (isArray) {
        if (state.arrayValues.length > 0) {
          resultsToSave.push({
            testId: id,
            keyIdx,
            value: state.arrayValues,
            note
          });
        }
      } else {
        if (state.scalarValue.trim() !== '') {
          let parsedVal: any = state.scalarValue;
          if (fullTest) {
            const tid = getTestValueTypeId(fullTest, keyIdx);
            if (tid === 1 || tid === 2) {
              const num = parseFloat(state.scalarValue);
              if (!isNaN(num)) parsedVal = num;
            } else if (tid === 3 || tid === 4) {
              const num = parseInt(state.scalarValue);
              if (!isNaN(num)) parsedVal = num;
            }
          }

          resultsToSave.push({
            testId: id,
            keyIdx,
            value: parsedVal,
            note
          });
        }
      }
    });

    onSave(resultsToSave);
  };

  return (
    <Dialog open={open} onClose={onClose} className={styles.dialogWide}>
      <DialogHeader>
        <h2>{isEditMode ? 'Edit Multiple Tests' : 'Add Multiple Test Results'}</h2>
      </DialogHeader>
      <DialogContent>
        <form id="multiple-tests-form" onSubmit={handleSubmit}>
          {sortedApplicableTests.length === 0 ? (
            <p className={styles.noTestsMessage}>No applicable tests found for this reception.</p>
          ) : (
            sortedApplicableTests.map(({ id, keyIdx, name, fullTest }) => {
              const testKey = `${id}_${keyIdx}`;
              const state = testStates[testKey] || {
                scalarValue: '',
                arrayValues: [],
                newArrayInput: '',
                editingArrayIndex: null,
                draggedIndex: null
              };

              const isArray = fullTest ? isArrayTest(fullTest) : false;

              return (
                <div key={testKey} className={styles.testRow}>
                  <label htmlFor={`test-${testKey}`} className={styles.label}>
                    {getDisplayLabel(name, fullTest, keyIdx)}:
                  </label>

                  {isArray ? (
                    <div>
                      {state.arrayValues.length > 0 && (
                        <ul className={`${styles.arrayItemList} item-list`}>
                          {state.arrayValues.map((val, idx) => (
                            <li 
                              key={idx}
                              className={`${styles.arrayItem} ${state.draggedIndex === idx ? styles.dragging : ''}`}
                              draggable
                              onDragStart={() => handleDragStart(testKey, idx)}
                              onDragEnter={() => handleDragEnter(testKey, idx)}
                              onDragOver={(e) => e.preventDefault()}
                              onDragEnd={() => handleDragEnd(testKey)}
                            >
                              <span>{getDisplayValue(fullTest, keyIdx, val)}</span>
                              <div className={styles.arrayItemActions}>
                                <button 
                                  type="button" 
                                  onClick={() => editArrayItem(testKey, idx)} 
                                  className="action-button edit-button small-button"
                                >
                                  Edit
                                </button>
                                <button 
                                  type="button" 
                                  onClick={() => removeArrayItem(testKey, idx)} 
                                  className="action-button delete-button small-button"
                                >
                                  Delete
                                </button>
                                <span 
                                  className={`drag-handle ${styles.dragHandle}`}
                                  onMouseDown={() => setActiveDragTestKey(testKey)}
                                  onMouseUp={() => setActiveDragTestKey(null)}
                                >
                                  ⠿
                                </span>
                              </div>
                            </li>
                          ))}
                        </ul>
                      )}

                      <div className={styles.arrayInputContainer}>
                        <div className={styles.arrayInput}>
                          {renderControl(
                            fullTest, 
                            keyIdx,
                            state.newArrayInput, 
                            val => handleNewArrayInputChange(testKey, val),
                            '-- Select Value --'
                          )}
                        </div>
                        <button 
                          type="button" 
                          onClick={() => addOrUpdateArrayItem(testKey, fullTest, keyIdx)} 
                          className="action-button primary small-button"
                        >
                          {state.editingArrayIndex !== null ? 'Update' : 'Add'}
                        </button>
                        {state.editingArrayIndex !== null && (
                          <button 
                            type="button" 
                            onClick={() => cancelEditArrayItem(testKey)} 
                            className="action-button secondary small-button"
                          >
                            Cancel
                          </button>
                        )}
                      </div>
                    </div>
                  ) : (
                    <div>
                      {renderControl(
                        fullTest,
                        keyIdx,
                        state.scalarValue,
                        val => handleScalarChange(testKey, val),
                        '-- No Selection --'
                      )}
                    </div>
                  )}
                </div>
              );
            })
          )}
        </form>
      </DialogContent>
      <DialogFooter>
        <button type="submit" form="multiple-tests-form" className="action-button primary">
          Save
        </button>
        <button type="button" onClick={onClose} className="action-button secondary">
          Cancel
        </button>
      </DialogFooter>
    </Dialog>
  );
};

export default MeasurementMultipleTestsDialog;
