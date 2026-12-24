import React from 'react';
import { Dialog, DialogHeader, DialogContent, DialogFooter } from '@/components/common/ui';
import styles from './SelectCrmDialog.module.css';
import type { FormParamValueDto } from '@/types/form';
import type { TestDto } from '@/types/test';
import type { CrmValueItemDto, CrmSelectionDto } from '@/types/measurement';
import { formatDate } from '@/lib/utils';

interface SelectCrmDialogProps {
  open: boolean;
  activeCrmParams: FormParamValueDto[];
  activeCrmTest: TestDto | null;
  crmLoading: boolean;
  crmValues: CrmValueItemDto[];
  crmSelections: Record<string, CrmSelectionDto>;
  onSelect: (item: CrmValueItemDto) => void;
  onClose: () => void;
  getDisplayValue: (param: FormParamValueDto, val: unknown) => string;
}

const getColumnLabel = (param: FormParamValueDto, test: TestDto | null): string => {
  const tv = test?.testValues?.find((v) => v.keyIdx === (param.keyIdx ?? 0));
  const baseLabel = tv?.note || tv?.key || param.name;
  const unit = tv?.unitName || param.unitName;
  return unit ? `${baseLabel} [${unit}]` : baseLabel;
};

const getItemValueForParam = (
  item: CrmValueItemDto,
  param: FormParamValueDto,
  test: TestDto | null
): unknown => {
  const isDict = test?.structureTypeId === 3;
  const keyIdx = param.keyIdx ?? 0;
  const rawVal =
    item.values && item.values[String(keyIdx)] !== undefined
      ? item.values[String(keyIdx)]
      : item.value;

  if (!isDict) {
    return rawVal;
  }

  const tv = test?.testValues?.find((v) => v.keyIdx === keyIdx);
  const dictKey = tv?.key || `k${keyIdx}`;
  return { [dictKey]: rawVal };
};

const SelectCrmDialog: React.FC<SelectCrmDialogProps> = ({
  open,
  activeCrmParams,
  activeCrmTest,
  crmLoading,
  crmValues,
  crmSelections,
  onSelect,
  onClose,
  getDisplayValue,
}) => {
  if (!open || activeCrmParams.length === 0) return null;

  const primaryParam = activeCrmParams[0];
  const isDictionary = activeCrmTest?.structureTypeId === 3;
  const titleName = activeCrmTest?.name || primaryParam.name;

  return (
    <Dialog open={open} onClose={onClose} className={styles.dialogCrm}>
      <DialogHeader>
        <h2>Select Certified Reference Value for {titleName}</h2>
      </DialogHeader>
      <DialogContent>
        {crmLoading ? (
          <p>Loading certified reference values...</p>
        ) : crmValues.length === 0 ? (
          <p>No active, unexpired certified reference values found for this test.</p>
        ) : (
          <div className={styles.tableContainer}>
            <table className="data-table">
              <thead>
                <tr>
                  <th>Material Name</th>
                  <th>Lot</th>
                  <th>Source</th>
                  <th>Expires</th>
                  {isDictionary ? (
                    activeCrmParams.map((param) => (
                      <th key={`${param.testId}-${param.keyIdx ?? 0}`}>
                        {getColumnLabel(param, activeCrmTest)}
                      </th>
                    ))
                  ) : (
                    <th>Value</th>
                  )}
                  <th>Action</th>
                </tr>
              </thead>
              <tbody>
                {crmValues.map((item, idx) => {
                  const currentSelection = crmSelections[primaryParam.code];
                  const isSelected = Boolean(
                    currentSelection &&
                      ((item.source === 'Cert' &&
                        item.certificateId === currentSelection.certifiedReferenceCertificateId) ||
                        (item.source === 'Supplier' &&
                          item.controlCodeId === currentSelection.certifiedReferenceControlCodeId))
                  );
                  return (
                    <tr
                      key={`${item.source}-${item.certificateId ?? item.controlCodeId ?? idx}`}
                      className={isSelected ? 'highlighted-row' : ''}
                    >
                      <td>{item.materialName}</td>
                      <td>{item.lotCode}</td>
                      <td>{item.source}</td>
                      <td>{item.expirationDate ? formatDate(item.expirationDate) : '-'}</td>
                      {isDictionary ? (
                        activeCrmParams.map((param) => (
                          <td key={`${param.testId}-${param.keyIdx ?? 0}`}>
                            {getDisplayValue(param, getItemValueForParam(item, param, activeCrmTest))}
                          </td>
                        ))
                      ) : (
                        <td>
                          {getDisplayValue(
                            primaryParam,
                            getItemValueForParam(item, primaryParam, activeCrmTest)
                          )}
                        </td>
                      )}
                      <td>
                        <button
                          type="button"
                          onClick={() => onSelect(item)}
                          className="action-button primary small-button"
                        >
                          Select
                        </button>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </DialogContent>
      <DialogFooter>
        <button
          type="button"
          onClick={onClose}
          className="action-button secondary"
        >
          Cancel
        </button>
      </DialogFooter>
    </Dialog>
  );
};

export default SelectCrmDialog;
