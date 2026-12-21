import React, { useState, useEffect } from 'react';
import { 
  DetailView, 
  DetailViewHeader, 
  DetailViewContent, 
  DetailContainer, 
  DetailColumn, 
  DetailItem
} from '../common/ui';
import { 
  ConfirmationDialog, 
  CommentDialog,
  SelectDialog
} from '../common';
import TestDialog from './TestDialog';
import styles from './TestDetailView.module.css';
import type { TestDto, UpdateTestDto, TestEquipmentDto, TestReagentDto, TestValueDto } from '@/types/test';
import type { NormDto } from '@/types/norm';
import type { SopDto } from '@/types/sop';
import type { EquipmentDto } from '@/types/equipment';
import type { MaterialDto } from '@/types/material';
import testsService from '@/services/testsService';
import normsService from '@/services/normsService';
import sopsService from '@/services/sopsService';
import equipmentsService from '@/services/equipmentsService';
import materialsService from '@/services/materialsService';
import { formatDate, getEnumItems } from '@/lib/utils';

interface TestDetailViewProps {
  testId: number;
  onClose: (savedId?: number | null) => void;
  onTestUpdated?: (updatedTest: TestDto) => void;
  breadcrumbs?: string[];
}

const TestDetailView: React.FC<TestDetailViewProps> = ({ 
  testId, 
  onClose, 
  onTestUpdated,
  breadcrumbs = []
}) => {
  const [test, setTest] = useState<TestDto | null>(null);
  const [norms, setNorms] = useState<NormDto[]>([]);
  const [sops, setSops] = useState<SopDto[]>([]);
  const [associatedEquipments, setAssociatedEquipments] = useState<TestEquipmentDto[]>([]);
  const [allEquipments, setAllEquipments] = useState<EquipmentDto[]>([]);
  const [associatedReagents, setAssociatedReagents] = useState<TestReagentDto[]>([]);
  const [allMaterials, setAllMaterials] = useState<MaterialDto[]>([]);
  const [showEditDialog, setShowEditDialog] = useState(false);
  const [showEquipmentDialog, setShowEquipmentDialog] = useState(false);
  const [showReagentDialog, setShowReagentDialog] = useState(false);
  const [showConfirmationDialog, setShowConfirmationDialog] = useState(false);
  const [showDeactivateCommentDialog, setShowDeactivateCommentDialog] = useState(false);

  const fetchTestData = async () => {
    try {
      const data = await testsService.getTest(testId);
      setTest(data);
      if (onTestUpdated) {
        onTestUpdated(data);
      }
      if (data.normId) {
        sopsService.getSopsByNorm(data.normId).then(setSops);
      } else {
        setSops([]);
      }
      const equipments = await testsService.getTestEquipments(testId);
      setAssociatedEquipments(equipments);
      const reagents = await testsService.getTestReagents(testId);
      setAssociatedReagents(reagents);
    } catch (err) {
      console.error('Failed to fetch test data', err);
    }
  };

  useEffect(() => {
    fetchTestData();
    normsService.getAllNorms().then(setNorms);
    equipmentsService.getAllEquipments().then(setAllEquipments);
    materialsService.getAllMaterials().then(setAllMaterials);
  }, [testId]);

  const handleEquipmentSelectionSave = async (selectedIds: number[]) => {
    try {
      await testsService.updateTestEquipments(testId, { equipmentIds: selectedIds });
      setShowEquipmentDialog(false);
      const equipments = await testsService.getTestEquipments(testId);
      setAssociatedEquipments(equipments);
    } catch (err) {
      console.error('Failed to update test equipments', err);
    }
  };

  const handleReagentSelectionSave = async (selectedIds: number[]) => {
    try {
      await testsService.updateTestReagents(testId, { materialIds: selectedIds });
      setShowReagentDialog(false);
      const reagents = await testsService.getTestReagents(testId);
      setAssociatedReagents(reagents);
    } catch (err) {
      console.error('Failed to update test reagents', err);
    }
  };

  const handleEditSave = async (updatedTest: TestDto) => {
    try {
      const updateDto: UpdateTestDto = {
        name: updatedTest.name,
        code: updatedTest.code,
        description: updatedTest.description,
        structureTypeId: updatedTest.structureTypeId,
        isParam: updatedTest.isParam,
        forEnvironmentalControl: updatedTest.forEnvironmentalControl,
        forCertification: updatedTest.forCertification,
        forCertifiedReference: updatedTest.forCertifiedReference,
        normId: updatedTest.normId,
        normRef: updatedTest.normRef,
        sopId: updatedTest.sopId,
        nrOrd: updatedTest.nrOrd,
        isObsolete: updatedTest.isObsolete,
        testValues: updatedTest.testValues
      };
      await testsService.updateTest(updatedTest.id, updateDto);
      setShowEditDialog(false);
      fetchTestData();
    } catch (err) {
      console.error('Failed to update test', err);
    }
  };

  const handleToggleStatusClick = () => {
    if (!test) return;
    if (test.isObsolete) {
      setShowConfirmationDialog(true);
    } else {
      setShowDeactivateCommentDialog(true);
    }
  };

  const handleConfirmActivation = async () => {
    try {
      await testsService.toggleObsolete(testId, { isObsolete: false });
      setShowConfirmationDialog(false);
      fetchTestData();
    } catch (err) {
      console.error('Failed to activate test', err);
    }
  };

  const handleDeactivateSubmit = async (comment: string) => {
    try {
      await testsService.toggleObsolete(testId, { isObsolete: true, comments: comment });
      setShowDeactivateCommentDialog(false);
      fetchTestData();
    } catch (err) {
      console.error('Failed to deactivate test', err);
    }
  };

  if (!test) return null;

  return (
    <DetailView>
      <DetailViewHeader 
        title={`Test ${test.id}`} 
        onBack={() => onClose(testId)} 
        breadcrumbs={breadcrumbs} 
      />
      <DetailViewContent>
        <div className="page-container">
          <DetailContainer>
            <DetailColumn>
              <DetailItem label="Name" value={test.name} />
              <DetailItem label="Description" value={test.description || "-"} />
              <DetailItem label="Code" value={test.code} />
              <DetailItem label="Structure Type" value={test.structureTypeName} />

              {(test.testValues && test.testValues.length > 0 ? [...test.testValues].sort((a, b) => a.keyIdx - b.keyIdx) : []).map((tv, index) => {
                const isDictionary = test.structureTypeId === 3;
                return (
                  <div key={index} style={{ border: '1px solid #e0e0e0', padding: '10px', borderRadius: '4px', marginBottom: '10px', background: '#f9f9f9' }}>
                    {isDictionary && (
                      <div style={{ fontWeight: 'bold', marginBottom: '8px', fontSize: '0.9rem', color: '#333' }}>
                        Item #{index + 1}
                      </div>
                    )}
                    {isDictionary && (
                      <>
                        <DetailItem label="Note" value={tv.note || "-"} />
                        <DetailItem label="Key" value={tv.key || "-"} />
                      </>
                    )}
                    <DetailItem label="Type" value={tv.typeName || "-"} />
                    {Number(tv.typeId) === 4 && (
                      <DetailItem 
                        label="Enum List" 
                        value={tv.enums && tv.enums.length > 0 ? getEnumItems(tv.enums).map(item => `[${item.value}] ${item.name}`).join('\n') : "-"} 
                      />
                    )}
                    <DetailItem label="Unit" value={tv.unitName || "-"} />
                    {test.forCertification && (
                      <>
                        <DetailItem label="Relative Uncertainty (%)" value={tv.relativeUncertaintyPct !== null && tv.relativeUncertaintyPct !== undefined ? tv.relativeUncertaintyPct : "-"} />
                        <DetailItem label="Default Coverage Factor (k)" value={tv.defaultCoverageFactorK !== null && tv.defaultCoverageFactorK !== undefined ? tv.defaultCoverageFactorK : "-"} />
                      </>
                    )}
                  </div>
                );
              })}
            </DetailColumn>
            <DetailColumn>
              <DetailItem label="Is Parameter" value={test.isParam ? "Yes" : "No"} />
              <DetailItem label="For Environmental Control" value={test.forEnvironmentalControl ? "Yes" : "No"} />
              <DetailItem label="For Certification" value={test.forCertification ? "Yes" : "No"} />
              <DetailItem label="For Certified Reference" value={test.forCertifiedReference ? "Yes" : "No"} />
              <DetailItem label="Norm" value={norms.find(n => n.id === test.normId)?.name || "-"} />
              <DetailItem label="Norm Ref" value={test.normRef || "-"} />
              <DetailItem label="SOP" value={sops.find(s => s.id === test.sopId) ? `${sops.find(s => s.id === test.sopId)?.docCode} - ${sops.find(s => s.id === test.sopId)?.title}` : "-"} />
              <DetailItem label="Is Form Validated" value={test.isFormValidated ? "Yes" : "No"} />
              <DetailItem label="Date Form Validated" value={formatDate(test.dateFormValidated)} />
              <DetailItem label="Order" value={test.nrOrd} />
              <DetailItem label="Date Created" value={formatDate(test.dateCreated)} />
              <DetailItem label="Is Obsolete" value={test.isObsolete ? "Yes" : "No"} />
              {test.isObsolete && (
                <>
                  <DetailItem label="Date Obsolete" value={formatDate(test.dateObsolete)} />
                  {test.commentsObsolete && <DetailItem label="Obsolete Comment" value={test.commentsObsolete} />}
                </>
              )}
            </DetailColumn>
          </DetailContainer>

          <div className={styles.actionButtons}>
            {!test.isObsolete && (
              <button onClick={() => setShowEditDialog(true)} className="action-button edit-button">Edit</button>
            )}
            <button 
              onClick={handleToggleStatusClick} 
              className={`action-button ${test.isObsolete ? 'secondary' : 'delete-button'}`}
            >
              {test.isObsolete ? 'Activate' : 'Deactivate'}
            </button>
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

          <div className={styles.manageTestsContainer}>
            <button onClick={() => setShowEquipmentDialog(true)} className="action-button secondary">Manage Equipments</button>
          </div>

          <h3 className="section-title">Associated Reagents</h3>
          {associatedReagents.length > 0 ? (
            <ul className="item-list">
              {associatedReagents.map(reg => (
                <li key={reg.id}>{reg.code} - {reg.name} {reg.casNumber ? `(CAS: ${reg.casNumber})` : ''}</li>
              ))}
            </ul>
          ) : (
            <p>No associated reagents</p>
          )}

          <div className={styles.manageTestsContainer}>
            <button onClick={() => setShowReagentDialog(true)} className="action-button secondary">Manage Reagents</button>
          </div>
        </div>
      </DetailViewContent>

      {showEditDialog && (
        <TestDialog 
          open={true} 
          testData={test} 
          onSave={handleEditSave} 
          onClose={() => setShowEditDialog(false)} 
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

      {showReagentDialog && (
        <SelectDialog 
          open={true}
          title="Select Reagents"
          items={allMaterials.filter(mat => mat.isReagent).map(mat => ({ id: mat.id, name: `${mat.name} (${mat.code})` }))}
          selectedIds={associatedReagents.map(reg => reg.id)}
          onSave={handleReagentSelectionSave}
          onClose={() => setShowReagentDialog(false)}
          idPrefix="reagent"
        />
      )}

      {showConfirmationDialog && (
        <ConfirmationDialog 
          open={true}
          title="Confirm Test Activation"
          message={`Are you sure you want to activate test ${test.name}?`}
          onConfirm={handleConfirmActivation}
          onCancel={() => setShowConfirmationDialog(false)}
        />
      )}

      {showDeactivateCommentDialog && (
        <CommentDialog 
          open={true}
          onSubmit={handleDeactivateSubmit}
          onClose={() => setShowDeactivateCommentDialog(false)}
        />
      )}
    </DetailView>
  );
};

export default TestDetailView;
