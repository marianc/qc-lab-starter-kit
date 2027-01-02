import React, { useState, useEffect } from 'react';
import { 
  DetailView, 
  DetailViewHeader, 
  DetailViewContent, 
  DetailContainer, 
  DetailColumn, 
  DetailItem,
  Dialog,
  DialogHeader,
  DialogContent,
  DialogFooter
} from '@/components/common/ui';
import { ConfirmationDialog, CommentDialog, NotificationDialog } from '@/components/common';
import SpecTestDialog from './SpecTestDialog';
import SignatureManifestBlock from '@/components/common/SignatureManifestBlock';
import styles from './SpecificationDetailView.module.css';
import type { UserSessionDto } from '@/types/auth';
import type { TestDto } from '@/types/test';
import { isArrayTest, getTestTypeName, getTestTypeId, getTestEnums, formatTestDisplayName, getTestValueTypeId, getTestValueEnums } from '@/types/test';
import type { SpecDto, SpecTestDto, SpecTestEvalDto } from '@/types/specification';
import type { SelectableItem } from '@/types/models';
import specificationsService from '@/services/specificationsService';
import testsService from '@/services/testsService';
import { formatDate, getEnumItems } from '@/lib/utils';

interface AvailableTestItem {
  id: number;
  keyIdx: number;
  name: string;
}

interface Props {
  specificationId: number;
  onClose: (savedId?: number | null) => void;
  breadcrumbs?: string[];
  currentUser: UserSessionDto | null;
  allTests?: TestDto[];
  certifiedTestIds?: number[];
}

const SpecificationDetailView: React.FC<Props> = ({
  specificationId,
  onClose,
  breadcrumbs = [],
  currentUser,
  allTests: initialAllTests,
  certifiedTestIds: initialCertifiedTestIds
}) => {
  const [spec, setSpec] = useState<SpecDto | null>(null);
  const [allTests, setAllTests] = useState<TestDto[]>(initialAllTests || []);
  const [availableTests, setAvailableTests] = useState<AvailableTestItem[]>([]);
  const [certifiedTestIds, setCertifiedTestIds] = useState<number[]>(initialCertifiedTestIds || []);
  const [isQCPersonnel, setIsQCPersonnel] = useState(false);
  
  const [showSpecTestDialog, setShowSpecTestDialog] = useState(false);
  const [showCancelDialog, setShowCancelDialog] = useState(false);
  const [showSubmitDialog, setShowSubmitDialog] = useState(false);
  const [showConfirmDeleteSpec, setShowConfirmDeleteSpec] = useState(false);
  const [showConfirmDeleteSpecTest, setShowConfirmDeleteSpecTest] = useState(false);
  
  const [testIdToDelete, setTestIdToDelete] = useState<number | null>(null);
  const [testKeyIdxToDelete, setTestKeyIdxToDelete] = useState<number>(0);
  const [editableTest, setEditableTest] = useState<SpecTestDto | null>(null);
  const [editableTestOriginalId, setEditableTestOriginalId] = useState<number | null>(null);
  const [editableTestKeyIdx, setEditableTestKeyIdx] = useState<number>(0);
  const [errorMessage, setErrorMessage] = useState<string | null>(null);
  const [signatureRefreshKey, setSignatureRefreshKey] = useState(0);

  useEffect(() => {
    setIsQCPersonnel(currentUser?.roles.includes('QcPers') || false);
    loadData();
  }, [specificationId, currentUser]);

  const loadData = async () => {
    try {
      const data = await specificationsService.getSpec(specificationId);
      if (data) {
        setSpec(data);
        
        const currentCertifiedIds = initialCertifiedTestIds || data.certifiedTests || [];
        setCertifiedTestIds(currentCertifiedIds);

        let currentAllTests = initialAllTests;
        if (!currentAllTests) {
          currentAllTests = await testsService.getAllTests();
        }
        if (currentAllTests) {
          setAllTests(currentAllTests);
        }

        if (data.tests) {
          const updatedTests = data.tests.map((test: SpecTestDto) => {
            const fullTest = currentAllTests?.find(t => t.id === test.testId);
            if (fullTest) {
              return { ...test, testName: formatTestDisplayName(fullTest, test.keyIdx) };
            }
            return test;
          }).sort((a: SpecTestDto, b: SpecTestDto) => a.nrOrd - b.nrOrd);
          data.tests = updatedTests;
        }
        loadAvailableTests(data, currentAllTests || []);
      }
    } catch (err) {
      console.error('Failed to load specification data', err);
    }
  };

  const loadAvailableTests = (specData: SpecDto, allTestsData: TestDto[]) => {
    const applicableTestIds = specData.applicableTests || [];
    const allowedKeys = specData.applicableTestKeys && specData.applicableTestKeys.length > 0
      ? new Set(specData.applicableTestKeys.map(k => `${k.testId}_${k.keyIdx}`))
      : null;
    const currentTestKeys = specData.tests?.map((t: SpecTestDto) => `${t.testId}_${t.keyIdx || 0}`) || [];
    
    const available: AvailableTestItem[] = [];
    for (const t of allTestsData) {
      if (t.isParam || !applicableTestIds.includes(t.id)) continue;
      if (t.structureTypeId === 3 && t.testValues && t.testValues.length > 0) {
        for (const tv of t.testValues) {
          const key = `${t.id}_${tv.keyIdx}`;
          if (allowedKeys && !allowedKeys.has(key)) continue;
          if (!currentTestKeys.includes(key)) {
            available.push({
              id: t.id,
              keyIdx: tv.keyIdx,
              name: formatTestDisplayName(t, tv.keyIdx)
            });
          }
        }
      } else {
        const key = `${t.id}_0`;
        if (allowedKeys && !allowedKeys.has(key)) continue;
        if (!currentTestKeys.includes(key)) {
          available.push({
            id: t.id,
            keyIdx: 0,
            name: formatTestDisplayName(t, 0)
          });
        }
      }
    }
    setAvailableTests(available);
  };

  const getFormattedValue = (testId: number, keyIdx: number, value: number) => {
    const test = allTests.find(t => t.id === testId);
    if (!test) return value.toString();

    const tid = getTestValueTypeId(test, keyIdx);
    if (tid === 3) return value === 1 ? "Yes" : "No";
    const enums = getTestValueEnums(test, keyIdx);
    if (tid === 4 && enums) {
      return getEnumItems(enums).find(e => Math.abs(e.value - value) < 0.001)?.name || value.toString();
    }
    if (tid === 1) return value.toFixed(0);
    return value.toString();
  };

  const formatYesNo = (value?: number | null) => {
    if (value === undefined || value === null) return "Error";
    return value === 1 ? "Yes" : "No";
  };

  const handleSaveSpecTest = async (testData: SpecTestDto) => {
    if (!spec) return;
    try {
      if (editableTestOriginalId !== null) {
        await specificationsService.updateSpecTest(spec.id, editableTestOriginalId, editableTestKeyIdx, {
          condition: testData.condition,
          conditionNote: testData.conditionNote,
          useUncertainty: testData.useUncertainty,
          testFrequency: testData.testFrequency,
          evals: testData.evals
        });
      } else {
        await specificationsService.addSpecTest(spec.id, {
          testId: testData.testId,
          keyIdx: testData.keyIdx,
          condition: testData.condition,
          conditionNote: testData.conditionNote,
          useUncertainty: testData.useUncertainty,
          testFrequency: testData.testFrequency,
          evals: testData.evals
        });
      }
      setShowSpecTestDialog(false);
      setEditableTest(null);
      setEditableTestOriginalId(null);
      setEditableTestKeyIdx(0);
      await loadData();
    } catch (err: any) {
      setErrorMessage(err.message);
    }
  };

  const handleConfirmDeleteSpecTest = async () => {
    if (spec && testIdToDelete !== null) {
      await specificationsService.deleteSpecTest(spec.id, testIdToDelete, testKeyIdxToDelete);
      setTestIdToDelete(null);
      setTestKeyIdxToDelete(0);
      setShowConfirmDeleteSpecTest(false);
      await loadData();
    }
  };

  const handleOpenSubmitDialog = () => {
    setErrorMessage(null);
    if (!spec?.tests || spec.tests.length === 0) {
      setErrorMessage("Cannot submit specification without tests. Please add at least one test.");
      return;
    }
    if (spec.tests.some((t: SpecTestDto) => !t.evals || t.evals.length === 0)) {
      const testsWithoutEvals = spec.tests
        .filter((t: SpecTestDto) => !t.evals || t.evals.length === 0)
        .map((t: SpecTestDto) => t.testName);
      setErrorMessage(`Cannot submit specification. The following tests do not have any validation tests defined: ${testsWithoutEvals.join(", ")}. Please edit each test and add at least one evaluation.`);
      return;
    }
    setShowSubmitDialog(true);
  };

  const handleSubmit = async (comment: string) => {
    if (!spec) return;
    try {
      await specificationsService.submitSpec(spec.id, { 
        commentsSubmitted: comment,
        commentsCancelled: null
      });
      setShowSubmitDialog(false);
      setSignatureRefreshKey(prev => prev + 1);
      await loadData();
    } catch (err: any) {
      setErrorMessage(err.message);
      setShowSubmitDialog(false);
    }
  };

  const handleCancelSpec = async (reason: string) => {
    if (!spec) return;
    try {
      await specificationsService.cancelSpec(spec.id, { 
        commentsCancelled: reason,
        commentsSubmitted: null
      });
      setShowCancelDialog(false);
      setSignatureRefreshKey(prev => prev + 1);
      await loadData();
    } catch (err: any) {
      setShowCancelDialog(false);
      setErrorMessage(err.message || 'Failed to cancel specification');
    }
  };

  const handleDuplicateSpec = async () => {
    if (!spec) return;
    const res = await specificationsService.duplicateSpec(spec.id, { 
      commentsSubmitted: null,
      commentsCancelled: null
    });
    onClose(res.id);
  };

  const confirmDeleteSpec = async () => {
    if (spec) {
      try {
        await specificationsService.deleteSpec(spec.id);
        setShowConfirmDeleteSpec(false);
        onClose(null);
      } catch (err: any) {
        setShowConfirmDeleteSpec(false);
        setErrorMessage(err.message || 'Failed to delete specification');
      }
    }
  };

  if (!spec) return null;

  return (
    <DetailView>
      <DetailViewHeader 
        title={`Specification ${spec.id}`} 
        onBack={() => onClose(specificationId)} 
        breadcrumbs={breadcrumbs} 
      />
      <DetailViewContent>
        <div className="page-container">
          <DetailContainer>
            <DetailColumn title="Info">
              <DetailItem label="Material" value={spec.materialName || "-"} />
              <DetailItem label="Norm" value={spec.normName || "-"} />
            </DetailColumn>
            <DetailColumn title="Status">
              <DetailItem label="Status" value={spec.status} />
              <DetailItem label={spec.isSubmitted ? "Submitted By" : "Created By"} value={spec.userSubmittedTag || "-"} />
              <DetailItem label={spec.isSubmitted ? "Submitted Date" : "Created Date"} value={formatDate(spec.dateSubmitted)} />
              {spec.commentsSubmitted && (
                <DetailItem label={spec.isSubmitted ? "Submission Comments" : "Creation Comments"} value={spec.commentsSubmitted} />
              )}

              {spec.dateCancelled && (
                <div className={styles.cancellationInfo}>
                  <h4>Cancellation Information</h4>
                  <DetailItem label="Date Cancelled:" value={formatDate(spec.dateCancelled)} />
                  <DetailItem label="Cancelled By:" value={spec.userCancelledTag || "-"} />
                  <DetailItem label="Cancellation Comments:" value={spec.commentsCancelled || "-"} />
                </div>
              )}
            </DetailColumn>
          </DetailContainer>

          <h3 className="section-title">Specification Tests</h3>

          {isQCPersonnel && !spec.isSubmitted && !spec.dateCancelled && (
            <button 
              onClick={() => { setEditableTest(null); setEditableTestOriginalId(null); setShowSpecTestDialog(true); }} 
              className="action-button primary add-test-button"
            >
              Add Test
            </button>
          )}

          <table className="data-table">
            <thead>
              <tr>
                <th>Test</th>
                <th>Measurement Unit</th>
                <th>Condition</th>
                <th>Note</th>
                <th>Use Uncertainty</th>
                <th>Frequency</th>
                <th>Actions</th>
              </tr>
            </thead>
            <tbody>
              {spec.tests?.map((test: SpecTestDto) => (
                <tr key={`${test.testId}-${test.keyIdx}`}>
                  <td>{test.testName}{certifiedTestIds.includes(test.testId) ? "" : " (?)"}</td>
                  <td>{test.unitName || "-"}</td>
                  <td>{test.condition}</td>
                  <td>{test.conditionNote}</td>
                  <td>{test.useUncertainty ? "Yes" : "No"}</td>
                  <td>{test.testFrequency}</td>
                  <td>
                    {isQCPersonnel && !spec.isSubmitted && !spec.dateCancelled && (
                      <>
                        <button 
                          onClick={() => { setEditableTest(test); setEditableTestOriginalId(test.testId); setEditableTestKeyIdx(test.keyIdx); setShowSpecTestDialog(true); }} 
                          className="action-button edit-button small-button"
                        >
                          Edit
                        </button>
                        <button 
                          onClick={() => { setTestIdToDelete(test.testId); setTestKeyIdxToDelete(test.keyIdx); setShowConfirmDeleteSpecTest(true); }} 
                          className="action-button delete-button small-button"
                        >
                          Remove
                        </button>
                      </>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>

          {errorMessage && <div className={styles.specErrorMessage}>{errorMessage}</div>}

          <p className="table-note"><i>Note: Tests marked with '(?)' are not configured for certification.</i></p>

          {isQCPersonnel && (
            <>
              <h3 className={`section-title ${styles.validationResultsTitle}`}>Validation Results</h3>
              <table className="data-table">
                <thead>
                  <tr>
                    <th>Test</th>
                    <th>Value</th>
                    <th>Condition Result</th>
                    <th>Expected Result</th>
                    <th>Assessment</th>
                    <th>Note</th>
                  </tr>
                </thead>
                <tbody>
                  {spec.tests?.map((test: SpecTestDto) => (
                    <React.Fragment key={`${test.testId}-${test.keyIdx}`}>
                      {test.evals?.map((evalItem: SpecTestEvalDto, i: number) => (
                        <tr key={`${test.testId}-${test.keyIdx}-${i}`}>
                          {i === 0 && <td rowSpan={test.evals.length}>{test.testName}</td>}
                          <td>{getFormattedValue(test.testId, test.keyIdx, evalItem.value)}</td>
                          <td>{formatYesNo(evalItem.result)}</td>
                          <td>{formatYesNo(evalItem.expectedResult)}</td>
                          <td>
                            <span className={`status-badge ${evalItem.isMatch ? "success" : "error"}`}>
                              {evalItem.isMatch ? "PASS" : "FAIL"}
                            </span>
                          </td>
                          <td>{evalItem.note}</td>
                        </tr>
                      ))}
                    </React.Fragment>
                  ))}
                </tbody>
              </table>
            </>
          )}

          <SignatureManifestBlock key={signatureRefreshKey} entityName="specs" entityId={spec.id} />

          <div className={styles.formActionsBar}>
            {isQCPersonnel && !spec.isSubmitted && !spec.dateCancelled && (
              <>
                <button onClick={handleOpenSubmitDialog} className="action-button primary">Submit</button>
                <button onClick={() => setShowConfirmDeleteSpec(true)} className="action-button delete-button">Delete</button>
              </>
            )}
            {isQCPersonnel && spec.isSubmitted && !spec.dateCancelled && (
              <>
                <button 
                  onClick={async () => {
                    try {
                      await specificationsService.downloadPdf(spec.id);
                    } catch (err: any) {
                      setErrorMessage(err.message || 'Failed to generate specification PDF report');
                    }
                  }} 
                  className="action-button secondary"
                >
                  Print to PDF
                </button>
                <button onClick={handleDuplicateSpec} className="action-button primary">Duplicate Spec</button>
                <button onClick={() => setShowCancelDialog(true)} className="action-button delete-button">Cancel Spec</button>
              </>
            )}
          </div>
        </div>

        {showSpecTestDialog && (
          <SpecTestDialog 
            open={true}
            test={editableTest}
            availableTests={availableTests}
            certifiedTestIds={certifiedTestIds}
            isEditMode={editableTestOriginalId !== null}
            onSave={handleSaveSpecTest}
            onClose={() => setShowSpecTestDialog(false)}
          />
        )}

        {showCancelDialog && (
          <CommentDialog 
            open={true}
            title="Enter Cancellation Reason"
            onClose={() => setShowCancelDialog(false)}
            onSubmit={handleCancelSpec}
          />
        )}

        {showSubmitDialog && (
          <CommentDialog 
            open={true}
            onClose={() => setShowSubmitDialog(false)}
            onSubmit={handleSubmit}
          />
        )}

        <ConfirmationDialog 
          open={showConfirmDeleteSpec}
          title="Delete Specification"
          message="Are you sure you want to delete this specification?"
          onConfirm={confirmDeleteSpec}
          onCancel={() => setShowConfirmDeleteSpec(false)}
        />

        <ConfirmationDialog 
          open={showConfirmDeleteSpecTest}
          title="Remove Test"
          message="Are you sure you want to remove this test from the specification?"
          onConfirm={handleConfirmDeleteSpecTest}
          onCancel={() => setShowConfirmDeleteSpecTest(false)}
        />

        <NotificationDialog 
          open={!!errorMessage}
          title="Cannot Complete Operation"
          message={errorMessage || ""}
          onClose={() => setErrorMessage(null)}
        />
      </DetailViewContent>
    </DetailView>
  );
};

export default SpecificationDetailView;
