import React, { useEffect, useState } from 'react';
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
import SelectDialog from '@/components/common/SelectDialog';
import SelectSopVersionsDialog, { type SopVersionSelectItem } from './SelectSopVersionsDialog';
import SelectReagentLotsDialog from './SelectReagentLotsDialog';
import MeasurementTestDialog from './MeasurementTestDialog';
import MeasurementMultipleTestsDialog from './MeasurementMultipleTestsDialog';
import type { TestDto, TestEquipmentDto } from '@/types/test';
import { isArrayTest, getTestTypeName, getTestUnitName, getTestTypeId, getTestEnums, formatTestDisplayName, getTestValueTypeName, getTestValueTypeId, getTestValueEnums } from '@/types/test';
import type { MeasurementSopVersionDto, SopDto } from '@/types/sop';
import type { EquipmentDto } from '@/types/equipment';
import type { FormDto } from '@/types/form';
import type { ReceptionDetailDto } from '@/types/reception';
import type { MeasurementTestDetailDto, MeasurementTestDto, MeasurementReagentLotDto, MeasurementApplicableReagentLotDto } from '@/types/measurement';
import measurementsService from '@/services/measurementsService';
import equipmentsService from '@/services/equipmentsService';
import { formatDate, getEnumItems } from '@/lib/utils';
import styles from './TestResultsDetailView.module.css';

interface Props {
  measurementId: number;
  onClose: () => void;
  breadcrumbs: string[];
  allTests: TestDto[];
  allForms: FormDto[];
  reception: ReceptionDetailDto;
}

const TestResultsDetailView: React.FC<Props> = ({ 
  measurementId, 
  onClose, 
  breadcrumbs, 
  allTests, 
  allForms,
  reception
}) => {
  const { user: currentUser } = useAuthStore();
  const [measurement, setMeasurement] = useState<MeasurementTestDetailDto | null>(null);
  const [applicableTests, setApplicableTests] = useState<{id: number, keyIdx: number, name: string}[]>([]);
  const [associatedEquipments, setAssociatedEquipments] = useState<TestEquipmentDto[]>([]);
  const [associatedSopVersions, setAssociatedSopVersions] = useState<MeasurementSopVersionDto[]>([]);
  const [associatedReagentLots, setAssociatedReagentLots] = useState<MeasurementReagentLotDto[]>([]);
  const [allEquipments, setAllEquipments] = useState<EquipmentDto[]>([]);
  const [showDialog, setShowDialog] = useState(false);
  const [showMultipleDialog, setShowMultipleDialog] = useState(false);
  const [showCommentDialog, setShowCommentDialog] = useState(false);
  const [showEquipmentDialog, setShowEquipmentDialog] = useState(false);
  const [showSopVersionsDialog, setShowSopVersionsDialog] = useState(false);
  const [showReagentLotsDialog, setShowReagentLotsDialog] = useState(false);
  const [applicableSopVersions, setApplicableSopVersions] = useState<SopVersionSelectItem[]>([]);
  const [applicableReagentLots, setApplicableReagentLots] = useState<MeasurementApplicableReagentLotDto[]>([]);
  const [showDeleteConfirmation, setShowDeleteConfirmation] = useState(false);
  const [showConfirmDeleteTest, setShowConfirmDeleteTest] = useState(false);
  const [testToDelete, setTestToDelete] = useState<MeasurementTestDto | null>(null);
  const [editableTest, setEditableTest] = useState<MeasurementTestDto | undefined>();

  useEffect(() => {
    fetchMeasurement();
    equipmentsService.getAllEquipments().then(setAllEquipments);
  }, [measurementId]);

  const fetchMeasurement = async () => {
    try {
      const data = await measurementsService.getMeasurementTest(measurementId);
      setMeasurement(data);
      
      const appTests: { id: number; keyIdx: number; name: string }[] = [];
      for (const t of allTests.filter(t => reception.applicableTests.includes(t.id))) {
        if (t.structureTypeId === 3 && t.testValues && t.testValues.length > 0) {
          for (const tv of t.testValues) {
            const displayName = formatTestDisplayName(t, tv.keyIdx);
            const typeName = getTestValueTypeName(t, tv.keyIdx);
            appTests.push({
              id: t.id,
              keyIdx: tv.keyIdx,
              name: `${displayName} (${typeName})`
            });
          }
        } else {
          const displayName = formatTestDisplayName(t, 0);
          const typeName = getTestValueTypeName(t, 0);
          appTests.push({
            id: t.id,
            keyIdx: 0,
            name: `${displayName} (${typeName})`
          });
        }
      }
      setApplicableTests(appTests);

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
      console.error('Failed to fetch measurement:', err);
    }
  };

  const handleEquipmentSelectionSave = async (selectedIds: number[]) => {
    try {
      await measurementsService.updateMeasurementEquipments(measurementId, { equipmentIds: selectedIds });
      setShowEquipmentDialog(false);
      const equipments = await measurementsService.getMeasurementEquipments(measurementId);
      setAssociatedEquipments(equipments);
    } catch (err) {
      console.error('Failed to update measurement equipments', err);
    }
  };

  const handleSopVersionsSelectionSave = async (selectedIds: number[]) => {
    try {
      await measurementsService.updateMeasurementSopVersions(measurementId, { sopVersionIds: selectedIds });
      setShowSopVersionsDialog(false);
      const sops = await measurementsService.getMeasurementSopVersions(measurementId);
      setAssociatedSopVersions(sops);
    } catch (err) {
      console.error('Failed to update measurement SOP versions', err);
    }
  };

  const handleReagentLotsSelectionSave = async (selectedIds: number[]) => {
    try {
      await measurementsService.updateMeasurementReagentLots(measurementId, { controlCodeIds: selectedIds });
      setShowReagentLotsDialog(false);
      const reagentLots = await measurementsService.getMeasurementReagentLots(measurementId);
      setAssociatedReagentLots(reagentLots);
      const applicableReagents = await measurementsService.getMeasurementApplicableReagentLots(measurementId);
      setApplicableReagentLots(applicableReagents);
    } catch (err) {
      console.error('Failed to update measurement reagent lots', err);
    }
  };

  const getTestName = (testId: number, keyIdx: number = 0) => {
    const test = allTests.find(t => t.id === testId);
    if (!test) return 'Unknown';
    const displayName = formatTestDisplayName(test, keyIdx);
    const typeName = getTestValueTypeName(test, keyIdx);
    return `${displayName} (${typeName})`;
  };

  const getTestUnit = (testId: number, keyIdx: number = 0) => {
    const test = allTests.find(t => t.id === testId);
    if (!test) return '-';
    const tv = test.testValues?.find(v => v.keyIdx === keyIdx) || test.testValues?.[keyIdx];
    const unitName = tv?.unitName;
    return unitName && unitName.trim() !== '' ? unitName : '-';
  };

  const getFormattedValues = (test: MeasurementTestDto) => {
    const details = allTests.find(t => t.id === test.testId);
    const keyIdx = test.keyIdx ?? 0;
    let values: any[] = Array.isArray(test.value) ? test.value : [test.value];

    if (!details) return values.map(v => v?.toString() || '-');

    return values.map(v => {
      if (v === null || v === undefined || v === '') return '-';
      const tid = getTestValueTypeId(details, keyIdx);
      if (tid === 3) return v === 1 || v === true || v.toString().toLowerCase() === 'true' ? 'Yes' : 'No';
      const enums = getTestValueEnums(details, keyIdx);
      if (tid === 4 && enums) {
        const entry = getEnumItems(enums).find(e => e.value.toString() === v.toString());
        return entry ? entry.name : v.toString();
      }
      return v.toString();
    });
  };

  const openAddDialog = () => {
    setEditableTest({ testId: 0, keyIdx: 0, value: 0, note: null });
    setShowDialog(true);
  };

  const openEditDialog = (test: MeasurementTestDto) => {
    setEditableTest({ ...test });
    setShowDialog(true);
  };

  const handleSaveTest = async (savedTest: MeasurementTestDto) => {
    if (!measurement || !currentUser) return;
    
    try {
      const tests = [...(measurement.tests || [])];
      const existingIdx = tests.findIndex(t => t.testId === savedTest.testId && (t.keyIdx ?? 0) === (savedTest.keyIdx ?? 0));
      if (existingIdx > -1) {
        tests[existingIdx] = savedTest;
      } else {
        tests.push(savedTest);
      }

      await measurementsService.updateMeasurementTest(measurement.id, {
        comments: measurement.comments || null,
        useDefaultEquipment: measurement.useDefaultEquipment,
        isReported: measurement.isReported,
        tests
      });

      setShowDialog(false);
      fetchMeasurement();
    } catch (err) {
      console.error('Failed to save test:', err);
    }
  };

  const handleSaveMultipleTests = async (updatedTests: MeasurementTestDto[]) => {
    if (!measurement || !currentUser) return;

    try {
      if (updatedTests.length === 0) {
        // If all values were deleted/cleared, delete the entire measurement and close the detail view
        await measurementsService.deleteMeasurement(measurement.id);
        setShowMultipleDialog(false);
        onClose();
        return;
      }

      await measurementsService.updateMeasurementTest(measurement.id, {
        comments: measurement.comments || null,
        useDefaultEquipment: measurement.useDefaultEquipment,
        isReported: measurement.isReported,
        tests: updatedTests
      });

      setShowMultipleDialog(false);
      fetchMeasurement();
    } catch (err) {
      console.error('Failed to save multiple tests:', err);
    }
  };

  const promptDeleteTest = (test: MeasurementTestDto) => {
    setTestToDelete(test);
    setShowConfirmDeleteTest(true);
  };

  const handleDeleteTestConfirm = async () => {
    if (!measurement || !currentUser || !testToDelete) return;

    try {
      const newTests = measurement.tests?.filter(t => !(t.testId === testToDelete.testId && (t.keyIdx ?? 0) === (testToDelete.keyIdx ?? 0))) || [];
      if (newTests.length === 0) {
        // On deleting the last test record, delete the entire measurement and close detail view
        await measurementsService.deleteMeasurement(measurement.id);
        setShowConfirmDeleteTest(false);
        setTestToDelete(null);
        onClose();
        return;
      }

      await measurementsService.updateMeasurementTest(measurement.id, {
        comments: measurement.comments || null,
        useDefaultEquipment: measurement.useDefaultEquipment,
        isReported: measurement.isReported,
        tests: newTests
      });
      setShowConfirmDeleteTest(false);
      setTestToDelete(null);
      fetchMeasurement();
    } catch (err) {
      console.error('Failed to delete test:', err);
      setShowConfirmDeleteTest(false);
      setTestToDelete(null);
    }
  };

  const handleSaveMeasurement = async (comment: string, useDefaultEquipment: boolean) => {
    if (!measurement || !currentUser) return;
    try {
      await measurementsService.updateMeasurementTest(measurement.id, {
        comments: comment,
        useDefaultEquipment: useDefaultEquipment,
        isReported: measurement.isReported,
        tests: measurement.tests
      });
      setShowCommentDialog(false);
      fetchMeasurement();
    } catch (err) {
      console.error('Failed to save measurement details:', err);
    }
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

  if (!measurement) return <div>Loading measurement details...</div>;

  const availableTestsForDialog = applicableTests.filter(t => 
    (t.id === editableTest?.testId && t.keyIdx === (editableTest?.keyIdx ?? 0)) || 
    !measurement.tests?.some(mt => mt.testId === t.id && (mt.keyIdx ?? 0) === t.keyIdx)
  );

  return (
    <DetailView>
      <DetailViewHeader title="Test Results" onBack={onClose} breadcrumbs={breadcrumbs} />
      <DetailViewContent>
        <div className="test-results-form">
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

          <h2 className="section-title">Tests</h2>
          {!measurement.isReadonly && (
            <div className={styles.testsButtonsContainer}>
              <button onClick={openAddDialog} className="action-button primary">Add Test</button>
              <button onClick={() => setShowMultipleDialog(true)} className="action-button primary">Edit Multiple Tests</button>
            </div>
          )}
          <table className="data-table">
            <thead>
              <tr>
                <th>Test</th>
                <th>Unit</th>
                <th>Value</th>
                <th>Note</th>
                {!measurement.isReadonly && <th>Actions</th>}
              </tr>
            </thead>
            <tbody>
              {measurement.tests?.map((test, idx) => {
                const keyIdx = test.keyIdx ?? 0;
                return (
                  <tr key={idx}>
                    <td>{getTestName(test.testId, keyIdx)}</td>
                    <td>{getTestUnit(test.testId, keyIdx)}</td>
                    <td>
                      {getFormattedValues(test).map((val, vidx) => (
                        <div key={vidx}>{val}</div>
                      ))}
                    </td>
                    <td>{test.note}</td>
                    {!measurement.isReadonly && (
                      <td>
                        <button onClick={() => openEditDialog(test)} className="action-button edit-button small-button">Edit</button>
                        <button onClick={() => promptDeleteTest(test)} className="action-button delete-button small-button">Delete</button>
                      </td>
                    )}
                  </tr>
                );
              })}
            </tbody>
          </table>

          <div className="action-buttons">
            {!measurement.isReported && !measurement.isReadonly && (
              <button onClick={() => setShowDeleteConfirmation(true)} className="action-button delete-button">Delete Measurement</button>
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

          {!measurement.isReadonly && (
            <div className={`manageTestsContainer ${styles.mt1}`}>
              <button onClick={() => setShowEquipmentDialog(true)} className="action-button secondary">Manage Equipments</button>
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

          {!measurement.isReadonly && (
            <div className={`manageTestsContainer ${styles.mt1}`}>
              <button onClick={() => setShowSopVersionsDialog(true)} className="action-button secondary">Manage SOP Versions</button>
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

          {!measurement.isReadonly && (
            <div className={`manageTestsContainer ${styles.mt1}`}>
              <button onClick={() => setShowReagentLotsDialog(true)} className="action-button secondary">Manage Reagent Lots</button>
            </div>
          )}
        </div>

        {showDialog && (
          <MeasurementTestDialog 
            open={true}
            test={editableTest}
            availableTests={availableTestsForDialog}
            allTests={allTests}
            onSave={handleSaveTest}
            onClose={() => setShowDialog(false)}
            isEditMode={editableTest?.testId !== 0}
          />
        )}

        {showMultipleDialog && (
          <MeasurementMultipleTestsDialog
            open={true}
            applicableTests={applicableTests}
            allTests={allTests}
            existingTests={measurement.tests}
            onSave={handleSaveMultipleTests}
            onClose={() => setShowMultipleDialog(false)}
            isEditMode={true}
          />
        )}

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
          message="Are you sure you want to delete this measurement and all its tests?"
          onConfirm={handleDeleteConfirm}
          onCancel={() => setShowDeleteConfirmation(false)}
        />

        <ConfirmationDialog 
          open={showConfirmDeleteTest}
          title="Delete Test"
          message="Are you sure you want to delete this test?"
          onConfirm={handleDeleteTestConfirm}
          onCancel={() => {
            setShowConfirmDeleteTest(false);
            setTestToDelete(null);
          }}
        />
      </DetailViewContent>
    </DetailView>
  );
};

export default TestResultsDetailView;
