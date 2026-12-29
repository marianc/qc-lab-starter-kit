import React, { useEffect, useState, useMemo, useCallback } from 'react';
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
import TestFormEditDetailView from './TestFormEditDetailView';
import TestingFormA from './TestingFormA';
import type { TestDto, TestEquipmentDto } from '@/types/test';
import { formatTestDisplayName, getTestValueTypeId, getTestValueEnums } from '@/types/test';
import type { MeasurementSopVersionDto } from '@/types/sop';
import type { EquipmentDto } from '@/types/equipment';
import type { FormDto, FormParamValueDto } from '@/types/form';
import type { ReceptionDetailDto } from '@/types/reception';
import type {
  MeasurementParamDetailDto,
  MeasurementParamRowDto,
  MeasurementReagentLotDto,
  MeasurementApplicableReagentLotDto
} from '@/types/measurement';
import measurementsService from '@/services/measurementsService';
import formsService from '@/services/formsService';
import equipmentsService from '@/services/equipmentsService';
import reagentsService from '@/services/reagentsService';
import CertificateDetailView from '@/components/certificates/CertificateDetailView';
import SupplierLotDetailView from '@/components/reagents/SupplierLotDetailView';
import { formatDate, getEnumItems } from '@/lib/utils';
import styles from './TestFormDetailView.module.css';

interface Props {
  measurementId: number;
  formId: number;
  receptionId: number;
  onClose: () => void;
  breadcrumbs: string[];
  allTests: TestDto[];
  allForms: FormDto[];
  reception: ReceptionDetailDto;
}

interface MeasurementTableRow {
  key: string;
  testId: number;
  idx: number;
  testLabel: string;
  isParam: boolean;
  isPublic: boolean;
  isCalculated: boolean;
  unitName: string;
  formattedValues: string[];
  conditionNote: string;
  conformities: (boolean | null)[];
  forCertifiedReference: boolean;
  certificateId: number | null;
  controlCodeId: number | null;
  lotCode: string | null;
  isDictionary: boolean;
}

const TestFormDetailView: React.FC<Props> = ({
  measurementId,
  formId,
  receptionId,
  onClose,
  breadcrumbs,
  allTests,
  allForms,
  reception
}) => {
  const { user: currentUser } = useAuthStore();
  const [measurement, setMeasurement] = useState<MeasurementParamDetailDto | null>(null);
  const [formParamValues, setFormParamValues] = useState<FormParamValueDto[]>([]);
  const [formName, setFormName] = useState('');
  const [associatedEquipments, setAssociatedEquipments] = useState<TestEquipmentDto[]>([]);
  const [associatedSopVersions, setAssociatedSopVersions] = useState<MeasurementSopVersionDto[]>([]);
  const [associatedReagentLots, setAssociatedReagentLots] = useState<MeasurementReagentLotDto[]>([]);
  const [allEquipments, setAllEquipments] = useState<EquipmentDto[]>([]);

  const [selectedCertificateId, setSelectedCertificateId] = useState<number | null>(null);
  const [selectedSupplierLot, setSelectedSupplierLot] = useState<{
    controlCodeId: number;
    reagentId: number;
  } | null>(null);

  const [showEditMeasurements, setShowEditMeasurements] = useState(false);
  const [showCommentDialog, setShowCommentDialog] = useState(false);
  const [showDeleteConfirmation, setShowDeleteConfirmation] = useState(false);
  const [showEquipmentDialog, setShowEquipmentDialog] = useState(false);
  const [showSopVersionsDialog, setShowSopVersionsDialog] = useState(false);
  const [showReagentLotsDialog, setShowReagentLotsDialog] = useState(false);
  const [applicableSopVersions, setApplicableSopVersions] = useState<SopVersionSelectItem[]>([]);
  const [applicableReagentLots, setApplicableReagentLots] = useState<
    MeasurementApplicableReagentLotDto[]
  >([]);

  const currentForm = useMemo(
    () => allForms.find(form => form.id === formId) ?? null,
    [allForms, formId]
  );

  const loadInitialData = useCallback(async () => {
    if (currentForm) {
      setFormName(currentForm.name);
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
        crmSelections: {},
        params: []
      });
      setAssociatedEquipments([]);
      setAssociatedSopVersions([]);
      setAssociatedReagentLots([]);
      return;
    }

    try {
      const [
        formParams,
        data,
        equipments,
        sops,
        reagentLots,
        applicableSops,
        applicableReagents
      ] = await Promise.all([
        formsService.getFormParamValues(formId),
        measurementsService.getMeasurementParam(measurementId),
        measurementsService.getMeasurementEquipments(measurementId),
        measurementsService.getMeasurementSopVersions(measurementId),
        measurementsService.getMeasurementReagentLots(measurementId),
        measurementsService.getMeasurementApplicableSopVersions(measurementId),
        measurementsService.getMeasurementApplicableReagentLots(measurementId)
      ]);

      setFormParamValues(
        [...formParams].sort((a, b) => a.nrOrd - b.nrOrd || a.testId - b.testId || (a.keyIdx ?? 0) - (b.keyIdx ?? 0))
      );
      setMeasurement(data);
      setAssociatedEquipments(equipments);
      setAssociatedSopVersions(sops);
      setAssociatedReagentLots(reagentLots);

      const selectableItems: SopVersionSelectItem[] = applicableSops.map(
        (sop: MeasurementSopVersionDto) => ({
          id: sop.id,
          sopId: sop.sopId,
          docCode: sop.docCode,
          title: sop.title,
          versionNumber: sop.versionNumber,
          isActive: sop.isActive,
          name: `${sop.docCode} (v${sop.versionNumber}) - ${sop.title}`
        })
      );
      setApplicableSopVersions(selectableItems);
      setApplicableReagentLots(applicableReagents);
    } catch (err) {
      console.error('Failed to fetch measurement param:', err);
    }
  }, [currentForm, currentUser, formId, measurementId, receptionId]);

  useEffect(() => {
    void loadInitialData();
    equipmentsService.getAllEquipments().then(setAllEquipments).catch(console.error);
  }, [loadInitialData]);

  const formatSingleValue = useCallback(
    (testId: number, keyIdx: number, rawVal: number): string => {
      const test = allTests.find(t => t.id === testId);
      if (!test) return rawVal.toString();
      const typeId = getTestValueTypeId(test, keyIdx);
      if (typeId === 3) {
        return rawVal === 1 ? 'Yes' : 'No';
      }
      if (typeId === 4) {
        const enums = getTestValueEnums(test, keyIdx);
        if (enums) {
          const entry = getEnumItems(enums).find(e => e.value.toString() === rawVal.toString());
          if (entry) return entry.name;
        }
      }
      return rawVal.toString();
    },
    [allTests]
  );

  const getUnitName = useCallback(
    (testId: number, keyIdx: number): string => {
      const test = allTests.find(t => t.id === testId);
      if (!test) return '-';
      const tv = test.testValues?.find(v => v.keyIdx === keyIdx) || test.testValues?.[0];
      const unitName = tv?.unitName;
      return unitName && unitName.trim() !== '' ? unitName : '-';
    },
    [allTests]
  );

  const tableRows = useMemo<MeasurementTableRow[]>(() => {
    const rawParams: MeasurementParamRowDto[] = measurement?.params ?? [];
    const rows: MeasurementTableRow[] = [];

    for (const fp of formParamValues) {
      const keyIdx = fp.keyIdx ?? 0;
      const test = allTests.find(t => t.id === fp.testId);
      const isParam = test?.isParam ?? false;
      const structureTypeId = fp.structureTypeId || test?.structureTypeId || 1;
      const forCertifiedReference = test?.forCertifiedReference ?? false;
      const isDictionary = structureTypeId === 3;
      const displayName = formatTestDisplayName(test, keyIdx);
      const testLabel = `${displayName}${fp.isCalculated ? '*' : ''}${!isParam ? '!' : ''}`;
      const unitName = getUnitName(fp.testId, keyIdx);
      const conditionNote =
        fp.conditionNote && fp.conditionNote.trim() !== '' ? fp.conditionNote : '-';

      if (structureTypeId === 2) {
        const group = rawParams
          .filter(p => p.testId === fp.testId)
          .sort((a, b) => a.idx - b.idx);
        const first = group[0];

        rows.push({
          key: `arr-${fp.testId}`,
          testId: fp.testId,
          idx: 0,
          testLabel,
          isParam,
          isPublic: fp.isPublic,
          isCalculated: fp.isCalculated,
          unitName,
          formattedValues:
            group.length > 0 ? group.map(g => formatSingleValue(g.testId, 0, g.value)) : ['-'],
          conditionNote,
          conformities:
            group.length > 0
              ? group.map(g => (fp.hasCondition ? g.isConformingCondition : null))
              : [null],
          forCertifiedReference: first?.forCertifiedReference ?? forCertifiedReference,
          certificateId: first?.certifiedReferenceCertificateId ?? null,
          controlCodeId: first?.certifiedReferenceControlCodeId ?? null,
          lotCode: first?.certifiedReferenceLotCode ?? null,
          isDictionary: false
        });
      } else {
        const matched = rawParams.find(p => p.testId === fp.testId && p.idx === keyIdx);

        rows.push({
          key: `${fp.testId}-${keyIdx}-${fp.isCalculated ? 'calc' : 'input'}`,
          testId: fp.testId,
          idx: keyIdx,
          testLabel,
          isParam,
          isPublic: fp.isPublic,
          isCalculated: fp.isCalculated,
          unitName,
          formattedValues: matched ? [formatSingleValue(matched.testId, keyIdx, matched.value)] : ['-'],
          conditionNote,
          conformities: [matched && fp.hasCondition ? matched.isConformingCondition : null],
          forCertifiedReference: matched?.forCertifiedReference ?? forCertifiedReference,
          certificateId: matched?.certifiedReferenceCertificateId ?? null,
          controlCodeId: matched?.certifiedReferenceControlCodeId ?? null,
          lotCode: matched?.certifiedReferenceLotCode ?? null,
          isDictionary
        });
      }
    }

    return rows;
  }, [formParamValues, measurement?.params, allTests, formatSingleValue, getUnitName]);

  const handleOpenSupplierLot = async (controlCodeId: number) => {
    try {
      const lot = await reagentsService.getReagentLot(controlCodeId);
      setSelectedSupplierLot({ controlCodeId: lot.controlCodeId, reagentId: lot.materialId });
    } catch (err) {
      console.error('Failed to fetch supplier lot for CRM detail view', err);
    }
  };

  const renderCrmButton = (row: MeasurementTableRow) => {
    if (!row.forCertifiedReference) return null;
    if (row.certificateId) {
      return (
        <button
          type="button"
          onClick={() => setSelectedCertificateId(row.certificateId)}
          className="action-button secondary small-button"
        >
          Certificate #{row.certificateId}
        </button>
      );
    }
    if (row.controlCodeId) {
      const lotLabel = row.lotCode
        ? `Supplier Lot ${row.lotCode}`
        : `Supplier Lot ${row.controlCodeId}`;
      return (
        <button
          type="button"
          onClick={() => void handleOpenSupplierLot(row.controlCodeId!)}
          className="action-button secondary small-button"
        >
          {lotLabel}
        </button>
      );
    }
    return null;
  };

  const handleEquipmentSelectionSave = async (selectedIds: number[]) => {
    try {
      if (measurement && measurement.id > 0) {
        await measurementsService.updateMeasurementEquipments(measurement.id, {
          equipmentIds: selectedIds
        });
        const equipments = await measurementsService.getMeasurementEquipments(measurement.id);
        setAssociatedEquipments(equipments);
      }
      setShowEquipmentDialog(false);
    } catch (err) {
      console.error('Failed to update measurement equipments', err);
    }
  };

  const handleSopVersionsSelectionSave = async (selectedIds: number[]) => {
    try {
      if (measurement && measurement.id > 0) {
        await measurementsService.updateMeasurementSopVersions(measurement.id, {
          sopVersionIds: selectedIds
        });
        const sops = await measurementsService.getMeasurementSopVersions(measurement.id);
        setAssociatedSopVersions(sops);
      }
      setShowSopVersionsDialog(false);
    } catch (err) {
      console.error('Failed to update measurement SOP versions', err);
    }
  };

  const handleReagentLotsSelectionSave = async (selectedIds: number[]) => {
    try {
      if (measurement && measurement.id > 0) {
        await measurementsService.updateMeasurementReagentLots(measurement.id, {
          controlCodeIds: selectedIds
        });
        setShowReagentLotsDialog(false);
        const reagentLots = await measurementsService.getMeasurementReagentLots(measurement.id);
        setAssociatedReagentLots(reagentLots);
        const applicableReagents = await measurementsService.getMeasurementApplicableReagentLots(
          measurement.id
        );
        setApplicableReagentLots(applicableReagents);
      }
    } catch (err) {
      console.error('Failed to update measurement reagent lots', err);
    }
  };

  const handleSaveMeasurementDetails = async (comment: string, useDefaultEquipment: boolean) => {
    if (!measurement || measurement.id <= 0) {
      setShowCommentDialog(false);
      return;
    }

    try {
      await measurementsService.updateMeasurementParam(measurement.id, {
        comments: comment || null,
        useDefaultEquipment,
        isReported: measurement.isReported,
        measurementData: measurement.measurementData,
        crmSelections: measurement.crmSelections
      });
      setShowCommentDialog(false);
      await loadInitialData();
    } catch (err) {
      console.error('Failed to update measurement details:', err);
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

  const handleEditViewClose = async (saved?: boolean) => {
    setShowEditMeasurements(false);
    if (saved) {
      await loadInitialData();
    }
  };

  const renderEditOverlay = () => {
    if (!showEditMeasurements || !measurement) return null;

    const editProps = {
      measurementId: measurement.id,
      formId,
      receptionId,
      onClose: handleEditViewClose,
      breadcrumbs: [...breadcrumbs, `Testing Form: ${formName}`],
      allTests,
      allForms,
      reception
    };

    if (currentForm?.isCustomized && currentForm.customNav === 'TestingFormA') {
      return <TestingFormA {...editProps} />;
    }

    return <TestFormEditDetailView {...editProps} />;
  };

  if (!measurement) {
    return (
      <DetailView>
        <DetailViewHeader title="Testing Form" onBack={onClose} breadcrumbs={breadcrumbs} />
        <DetailViewContent>
          <p className={styles.loadingText}>Loading measurement details...</p>
        </DetailViewContent>
      </DetailView>
    );
  }

  return (
    <DetailView>
      <DetailViewHeader
        title={`Testing Form: ${formName}`}
        onBack={onClose}
        breadcrumbs={breadcrumbs}
      />
      <DetailViewContent>
        <div className="testing-form-generic">
          <DetailContainer>
            <DetailColumn>
              <DetailItem label="Measurement ID" value={measurement.id.toString()} />
              <DetailItem label="Comments" value={measurement.comments || '-'} />
              <DetailItem
                label="Use Default Equipment"
                value={measurement.useDefaultEquipment ? 'Yes' : 'No'}
              />
              {!measurement.isReadonly && (
                <div className={styles.commentActions}>
                  <button
                    onClick={() => setShowCommentDialog(true)}
                    className="action-button primary"
                  >
                    Edit
                  </button>
                </div>
              )}
            </DetailColumn>
            <DetailColumn>
              {measurement.userUpdatedTag && (
                <DetailItem label="Last Updated By" value={measurement.userUpdatedTag} />
              )}
              <DetailItem label="Last Updated Date" value={formatDate(measurement.dateUpdated || '')} />
              <DetailItem label="Is Reported" value={measurement.isReported ? 'Yes' : 'No'} />
              {measurement.isReported && measurement.userReportedTag && (
                <DetailItem label="User Reported" value={measurement.userReportedTag} />
              )}
            </DetailColumn>
          </DetailContainer>

          <h2>Form Data</h2>
          {tableRows.length > 0 ? (
            <table className="data-table">
              <thead>
                <tr>
                  <th>Test</th>
                  <th>Is Public</th>
                  <th>Is Calculated</th>
                  <th>Unit</th>
                  <th>Value</th>
                  <th>Condition</th>
                  <th>Conformity</th>
                  <th>Actions</th>
                </tr>
              </thead>
              <tbody>
                {tableRows.map((row, i) => {
                  const isCrmDict = row.isDictionary && row.forCertifiedReference;
                  const isFirstOfDictGroup =
                    !isCrmDict ||
                    i === 0 ||
                    tableRows[i - 1].testId !== row.testId ||
                    !tableRows[i - 1].isDictionary;

                  let dictRowSpan = 1;
                  if (isCrmDict && isFirstOfDictGroup) {
                    for (let j = i + 1; j < tableRows.length; j++) {
                      if (
                        tableRows[j].testId === row.testId &&
                        tableRows[j].isDictionary &&
                        tableRows[j].forCertifiedReference
                      ) {
                        dictRowSpan++;
                      } else {
                        break;
                      }
                    }
                  }

                  return (
                    <tr key={row.key}>
                      <td>{row.testLabel}</td>
                      <td className={styles.centeredCell}>
                        {row.isParam ? (
                          '-'
                        ) : (
                          <span className={`status-badge ${row.isPublic ? 'success' : 'secondary'}`}>
                            {row.isPublic ? 'Yes' : 'No'}
                          </span>
                        )}
                      </td>
                      <td className={styles.centeredCell}>
                        {row.isCalculated ? (
                          <span
                            className={styles.calcIcon}
                            title="Calculated"
                            aria-label="Calculated"
                          >
                            <svg
                              width="16"
                              height="16"
                              viewBox="0 0 24 24"
                              fill="none"
                              stroke="currentColor"
                              strokeWidth="2"
                              strokeLinecap="round"
                              strokeLinejoin="round"
                              aria-hidden="true"
                            >
                              <rect x="4" y="2" width="16" height="20" rx="2" />
                              <line x1="8" y1="6" x2="16" y2="6" />
                              <line x1="8" y1="11" x2="10" y2="11" />
                              <line x1="14" y1="11" x2="16" y2="11" />
                              <line x1="8" y1="15" x2="10" y2="15" />
                              <line x1="14" y1="15" x2="16" y2="15" />
                              <line x1="8" y1="19" x2="10" y2="19" />
                              <line x1="14" y1="19" x2="16" y2="19" />
                            </svg>
                          </span>
                        ) : (
                          '-'
                        )}
                      </td>
                      <td>{row.unitName}</td>
                      <td>
                        {row.formattedValues.map((val, vIdx) => (
                          <div key={vIdx}>{val}</div>
                        ))}
                      </td>
                      <td>{row.conditionNote}</td>
                      <td>
                        {row.conformities.map((conf, cIdx) => {
                          if (conf === null) return <div key={cIdx}>-</div>;
                          return (
                            <div key={cIdx}>
                              <span className={`status-badge ${conf ? 'success' : 'error'}`}>
                                {conf ? 'Pass' : 'Fail'}
                              </span>
                            </div>
                          );
                        })}
                      </td>
                      {isCrmDict ? (
                        isFirstOfDictGroup && (
                          <td rowSpan={dictRowSpan} className={styles.crmActionsCell}>
                            {renderCrmButton(row) ?? '-'}
                          </td>
                        )
                      ) : (
                        <td className={styles.crmActionsCell}>
                          {renderCrmButton(row) ?? '-'}
                        </td>
                      )}
                    </tr>
                  );
                })}
              </tbody>
            </table>
          ) : (
            <p className={styles.emptyTableMessage}>No measurement parameters recorded.</p>
          )}

          <div className={styles.formActionsBar}>
            {!measurement.isReadonly && (
              <button
                type="button"
                onClick={() => setShowEditMeasurements(true)}
                className="action-button primary"
              >
                Edit Measurements
              </button>
            )}
            {!measurement.isReported && !measurement.isReadonly && measurement.id > 0 && (
              <button
                type="button"
                onClick={() => setShowDeleteConfirmation(true)}
                className="action-button delete-button"
              >
                Delete
              </button>
            )}
          </div>

          <h3 className="section-title">Associated Equipments</h3>
          {associatedEquipments.length > 0 ? (
            <ul className="item-list">
              {associatedEquipments.map(eq => (
                <li key={eq.id}>
                  {eq.equipmentCode} - {eq.name} {eq.serialNumber ? `(${eq.serialNumber})` : ''}
                </li>
              ))}
            </ul>
          ) : (
            <p>No associated equipments</p>
          )}

          {!measurement.isReadonly && measurement.id > 0 && (
            <div className={`manageTestsContainer ${styles.mt1}`}>
              <button
                type="button"
                onClick={() => setShowEquipmentDialog(true)}
                className="action-button secondary"
              >
                Manage Equipments
              </button>
            </div>
          )}

          <h3 className={`section-title ${styles.mt15}`}>Associated SOP Versions</h3>
          {associatedSopVersions.length > 0 ? (
            <ul className="item-list">
              {associatedSopVersions.map(sop => (
                <li key={sop.id}>
                  {sop.docCode} (v{sop.versionNumber}) - {sop.title}{' '}
                  {sop.externalEdmsId ? `[EDMS: ${sop.externalEdmsId}]` : ''}
                </li>
              ))}
            </ul>
          ) : (
            <p>No associated SOP versions</p>
          )}

          {!measurement.isReadonly && measurement.id > 0 && (
            <div className={`manageTestsContainer ${styles.mt1}`}>
              <button
                type="button"
                onClick={() => setShowSopVersionsDialog(true)}
                className="action-button secondary"
              >
                Manage SOP Versions
              </button>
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

          {!measurement.isReadonly && measurement.id > 0 && (
            <div className={`manageTestsContainer ${styles.mt1}`}>
              <button
                type="button"
                onClick={() => setShowReagentLotsDialog(true)}
                className="action-button secondary"
              >
                Manage Reagent Lots
              </button>
            </div>
          )}
        </div>

        {showCommentDialog && (
          <MeasurementEditDialog
            open={true}
            title="Edit Measurement Details"
            initialComment={measurement.comments || ''}
            initialUseDefaultEquipment={measurement.useDefaultEquipment}
            onClose={() => setShowCommentDialog(false)}
            onSubmit={handleSaveMeasurementDetails}
          />
        )}

        {showEquipmentDialog && (
          <SelectDialog
            open={true}
            title="Select Equipments"
            items={allEquipments.map(eq => ({
              id: eq.id,
              name: `${eq.equipmentCode} - ${eq.name}`
            }))}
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
          message="Are you sure you want to delete this measurement?"
          onConfirm={handleDeleteConfirm}
          onCancel={() => setShowDeleteConfirmation(false)}
        />

        {selectedCertificateId && (
          <CertificateDetailView
            certificateId={selectedCertificateId}
            onClose={() => setSelectedCertificateId(null)}
            breadcrumbs={[...breadcrumbs, `Certificate #${selectedCertificateId}`]}
            allTests={allTests}
            currentUser={currentUser}
          />
        )}

        {selectedSupplierLot && (
          <SupplierLotDetailView
            controlCodeId={selectedSupplierLot.controlCodeId}
            reagentId={selectedSupplierLot.reagentId}
            onClose={() => setSelectedSupplierLot(null)}
            breadcrumbs={[...breadcrumbs, 'Supplier Lot']}
          />
        )}
      </DetailViewContent>

      {renderEditOverlay()}
    </DetailView>
  );
};

export default TestFormDetailView;
