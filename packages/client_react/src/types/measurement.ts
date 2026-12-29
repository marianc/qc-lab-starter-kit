export interface MeasurementDto {
  id: number;
  receptionId: number;
  formId: number | null;
  comments: string | null;
  isReported: boolean;
  isReadonly: boolean;
  userUpdatedId: number;
  userUpdatedTag: string | null;
  userReportedTag: string | null;
  dateUpdated: string;
  tests: MeasurementTestDto[];
  formParamsSchema: MeasurementFormParamSchemaDto[];
  formDataValues?: Record<string, any>;
}

export interface MeasurementTestDetailDto {
  id: number;
  receptionId: number;
  comments: string | null;
  useDefaultEquipment: boolean;
  isReported: boolean;
  isReadonly: boolean;
  userUpdatedId: number;
  userUpdatedTag: string | null;
  userReportedTag: string | null;
  dateUpdated: string;
  tests: MeasurementTestDto[];
}

export interface MeasurementParamDetailDto {
  id: number;
  receptionId: number;
  formId: number;
  comments: string | null;
  useDefaultEquipment: boolean;
  isReported: boolean;
  isReadonly: boolean;
  userUpdatedId: number;
  userUpdatedTag: string | null;
  userReportedTag: string | null;
  dateUpdated: string;
  formParamsSchema?: MeasurementFormParamSchemaDto[];
  measurementData: Record<string, any>;
  calculatedResults: Record<string, any>;
  conditionPass: Record<string, any>;
  crmSelections: Record<string, CrmSelectionDto>;
  params?: MeasurementParamRowDto[];
}

export interface MeasurementParamRowDto {
  testId: number;
  idx: number;
  value: number;
  isConformingCondition: boolean;
  hasCondition: boolean;
  conditionNote: string | null;
  certifiedReferenceCertificateId: number | null;
  certifiedReferenceControlCodeId: number | null;
  certifiedReferenceLotCode: string | null;
  certifiedReferenceSource: 'Cert' | 'Supplier' | null;
  forCertifiedReference: boolean;
  structureTypeId: number;
  nrOrd: number;
}

export interface CrmSelectionDto {
  certifiedReferenceCertificateId?: number | null;
  certifiedReferenceControlCodeId?: number | null;
  lotCode?: string | null;
  source?: 'Cert' | 'Supplier' | null;
}

export interface CrmValueItemDto {
  materialName: string;
  lotCode: string;
  source: 'Cert' | 'Supplier';
  expirationDate?: string;
  value: number;
  values?: Record<string, number>;
  certificateId?: number | null;
  controlCodeId?: number | null;
  testId: number;
}

export interface MeasurementTestDto {
  testId: number;
  keyIdx?: number;
  value: any;
  note: string | null;
}

export interface CreateMeasurementDto {
  receptionId: number;
  comments: string | null;
  isReported: boolean;
  formId: number | null;
}

export interface UpdateMeasurementTestBulkDto {
  comments: string | null;
  useDefaultEquipment: boolean;
  isReported: boolean;
  tests?: MeasurementTestDto[];
}

export interface UpdateMeasurementParamDto {
  comments: string | null;
  useDefaultEquipment: boolean;
  isReported: boolean;
  measurementData: Record<string, any>;
  crmSelections?: Record<string, CrmSelectionDto>;
}

export interface MeasurementFormParamSchemaDto {
  testId: number;
  keyIdx: number;
  code: string;
  name: string;
  typeId: number;
  isParam: boolean;
  isPublic?: boolean;
  structureTypeId: number;
  isCalculated: boolean;
  formula: string | null;
  defaultValue: number | null;
  nrOrd: number;
  codeRelatedArrays: string | null;
  conditionNote: string | null;
}

export interface AddMeasurementTestDto {
  testId: number;
  keyIdx?: number;
  value: any;
  note: string | null;
}

export interface MeasurementReagentLotDto {
  controlCodeId: number;
  controlCode: string;
  materialId: number;
  materialName: string;
  isProduced: boolean;
  statusName: string;
  quantity: number;
  unitName: string | null;
  expirationDate: string;
}

export interface MeasurementReagentLotOptionDto {
  controlCodeId: number;
  controlCode: string;
  statusId: number;
  statusName: string;
  quantity: number;
  unitName: string | null;
  expirationDate: string;
  isSelected: boolean;
}

export interface MeasurementApplicableReagentLotDto {
  materialId: number;
  materialName: string;
  lots: MeasurementReagentLotOptionDto[];
}

export interface UpdateMeasurementReagentLotsDto {
  controlCodeIds: number[];
}
