import React, { useState, useEffect, useCallback } from 'react';
import type {
  ReagentLotDto,
  ReagentSupplierLotCertTestDto,
  ReagentSupplierLotTestValueDto,
} from '@/types/reagent';
import type { TestDto } from '@/types/test';
import { getTestValueTypeId, getTestValueEnums } from '@/types/test';
import reagentsService from '@/services/reagentsService';
import testsService from '@/services/testsService';
import SupplierLotCertTestDialog from './SupplierLotCertTestDialog';
import { ConfirmationDialog } from '@/components/common';
import { getEnumItems } from '@/lib/utils';
import {
  DetailContainer,
  DetailColumn,
  DetailItem,
} from '@/components/common/ui';
import styles from './SupplierLotCertTestsSection.module.css';

interface SupplierLotCertTestsSectionProps {
  lot: ReagentLotDto;
  onLotUpdated?: () => void;
}

const SupplierLotCertTestsSection: React.FC<SupplierLotCertTestsSectionProps> = ({
  lot,
  onLotUpdated,
}) => {
  const [certTest, setCertTest] = useState<ReagentSupplierLotCertTestDto | null>(null);
  const [certReferenceTests, setCertReferenceTests] = useState<TestDto[]>([]);
  const [loading, setLoading] = useState(false);
  const [showDialog, setShowDialog] = useState(false);
  const [showDeleteConfirmation, setShowDeleteConfirmation] = useState(false);

  const fetchCertTest = useCallback(async () => {
    setLoading(true);
    try {
      const [data, tests] = await Promise.all([
        reagentsService.getSupplierLotCertTest(lot.controlCodeId),
        testsService.getCertifiedReferenceTests(),
      ]);
      setCertTest(data);
      setCertReferenceTests(tests);
    } catch (err) {
      console.error('Failed to fetch supplier lot certification test or tests', err);
    } finally {
      setLoading(false);
    }
  }, [lot.controlCodeId]);

  useEffect(() => {
    if (lot.isCertifiedReference) {
      fetchCertTest();
    }
  }, [lot.isCertifiedReference, fetchCertTest]);

  if (!lot.isCertifiedReference) {
    return null;
  }

  const handleAdd = () => {
    setShowDialog(true);
  };

  const handleEdit = () => {
    setShowDialog(true);
  };

  const handleDeleteClick = () => {
    setShowDeleteConfirmation(true);
  };

  const handleDeleteConfirm = async () => {
    try {
      await reagentsService.deleteSupplierLotCertTest(lot.controlCodeId);
      setShowDeleteConfirmation(false);
      fetchCertTest();
      if (onLotUpdated) onLotUpdated();
    } catch (err) {
      console.error('Failed to delete cert test', err);
      alert('Failed to delete cert test');
    }
  };

  const handleDialogClose = (saved: boolean) => {
    setShowDialog(false);
    if (saved) {
      fetchCertTest();
      if (onLotUpdated) onLotUpdated();
    }
  };

  const isDictionary = certTest?.structureTypeId === 3;
  const displayName = certTest
    ? !isDictionary && certTest.unitName
      ? `${certTest.testName} [${certTest.unitName}]`
      : certTest.testName
    : '';

  const formatItemValue = (item: ReagentSupplierLotTestValueDto): string => {
    if (item.value === null || item.value === undefined) return '-';
    if (!certTest) return String(item.value);
    const testDef = certReferenceTests.find((t) => t.id === certTest.testId);
    if (!testDef) return String(item.value);

    const typeId = getTestValueTypeId(testDef, item.idx);
    if (typeId === 3) {
      return item.value === 1 ? 'Yes' : 'No';
    }
    const enums = getTestValueEnums(testDef, item.idx);
    if (typeId === 4 && enums) {
      const entry = getEnumItems(enums).find((e) => String(e.value) === String(item.value));
      return entry ? entry.name : String(item.value);
    }
    return String(item.value);
  };

  const scalarValue = certTest?.values?.[0];

  return (
    <div className={styles.sectionContainer}>
      <div className={styles.sectionHeader}>
        <h3>Certified Reference Material (CRM) Test Value</h3>
        {!lot.isReadonly && !certTest && (
          <button onClick={handleAdd} className="action-button primary">
            Add Test Value
          </button>
        )}
      </div>

      {loading ? (
        <p>Loading certification test...</p>
      ) : !certTest ? (
        <p className={styles.emptyText}>No certification test value added yet.</p>
      ) : (
        <div>
          {isDictionary ? (
            <>
              <DetailContainer>
                <DetailColumn>
                  <DetailItem label="Test" value={displayName} />
                  <DetailItem label="Structure" value="Dictionary" />
                  <DetailItem
                    label="Traceability Statement"
                    value={certTest.traceabilityStatement || '-'}
                  />
                </DetailColumn>
              </DetailContainer>
              <div className={styles.tableWrapper}>
                <table className={styles.certTable}>
                  <thead>
                    <tr>
                      <th>Item</th>
                      <th>Unit</th>
                      <th>Value</th>
                      <th>Uncertainty</th>
                      <th>Coverage Factor (k)</th>
                    </tr>
                  </thead>
                  <tbody>
                    {certTest.values.map((item) => (
                      <tr key={item.idx}>
                        <td>{item.note || item.key || `Item ${item.idx}`}</td>
                        <td>{item.unitName || '-'}</td>
                        <td>{formatItemValue(item)}</td>
                        <td>{item.uncertaintyValue ?? '-'}</td>
                        <td>{item.coverageFactorK ?? '-'}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </>
          ) : (
            <DetailContainer>
              <DetailColumn>
                <DetailItem label="Test" value={displayName} />
                <DetailItem label="Value" value={scalarValue ? formatItemValue(scalarValue) : '-'} />
                <DetailItem
                  label="Uncertainty"
                  value={scalarValue?.uncertaintyValue?.toString() ?? '-'}
                />
                <DetailItem
                  label="Coverage Factor (k)"
                  value={scalarValue?.coverageFactorK?.toString() ?? '-'}
                />
                <DetailItem
                  label="Traceability Statement"
                  value={certTest.traceabilityStatement || '-'}
                />
              </DetailColumn>
            </DetailContainer>
          )}

          {!lot.isReadonly && (
            <div className={styles.actionsBar}>
              <button onClick={handleEdit} className="action-button edit-button">
                Edit
              </button>
              <button onClick={handleDeleteClick} className="action-button delete-button">
                Delete
              </button>
            </div>
          )}
        </div>
      )}

      {showDialog && (
        <SupplierLotCertTestDialog
          controlCodeId={lot.controlCodeId}
          materialId={lot.materialId}
          existingTest={certTest}
          onClose={handleDialogClose}
        />
      )}

      <ConfirmationDialog
        open={showDeleteConfirmation}
        title="Delete CRM Test Value"
        message="Are you sure you want to delete this certification test value?"
        onConfirm={handleDeleteConfirm}
        onCancel={() => {
          setShowDeleteConfirmation(false);
        }}
      />
    </div>
  );
};

export default SupplierLotCertTestsSection;
