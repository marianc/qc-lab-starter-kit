export interface FormDto {
  id: number;
  name: string;
  customNav: string | null;
  isCustomized: boolean;
  isCancelled: boolean;
  isSubmitted: boolean;
  isValidated: boolean;
  formParamValues: FormParamValueSimpleDto[];
}

export interface FormParamValueSimpleDto {
  testId: number;
  keyIdx: number;
  isCalculated: boolean;
  codeRelatedArrays: string | null;
  isRequired: boolean;
  defaultValue: number | null;
  nrOrd: number;
  conditionNote: string | null;
  isPublic: boolean;
}

export interface FormDetailDto {
  id: number;
  formGroupId: number;
  version: string | null;
  daysActiveForEditing: number;
  customNav: string | null;
  isCustomized: boolean;
  isSubmitted: boolean;
  userSubmittedId: number | null;
  userSubmittedTag: string | null;
  dateSubmitted: string | null;
  commentsSubmitted: string | null;
  isValidated: boolean;
  userValidatedTag: string | null;
  dateValidated: string | null;
  commentsValidated: string | null;
  isCancelled: boolean;
  userCancelledTag: string | null;
  dateCancelled: string | null;
  commentsCancelled: string | null;
  name: string;
}

export interface CreateFormDto {
  formGroupId: number;
  version: string;
  daysActiveForEditing?: number;
  customNav: string | null;
  isCustomized: boolean;
  submittedDate: string | null;
}

export interface UpdateFormDto {
  formGroupId: number;
  version: string;
  daysActiveForEditing?: number;
  customNav: string | null;
  isCustomized: boolean;
}

export interface FormConditionEvalDto {
  id: number;
  formId: number;
  testId: number;
  value: number;
  result: number | null;
  expectedResult: number;
  isMatch: boolean;
  note: string | null;
}

export interface FormParamValueDto {
  formId: number;
  testId: number;
  keyIdx: number;
  isCalculated: boolean;
  formula: string | null;
  codeRelatedArrays: string | null;
  isRequired: boolean;
  isPublic: boolean;
  defaultValue: number | null;
  nrOrd: number;
  nrOrdCalc: number;
  code: string;
  name: string;
  key: string;
  typeId: number;
  structureTypeId: number;
  unitName?: string | null;
  dependencies: string;
  isFormSubmitted: boolean;
  hasCondition: boolean;
  condition: string | null;
  conditionNote: string | null;
  evals: FormConditionEvalDto[];
}

export interface ReorderFormParamValueDto {
  testId: number;
  keyIdx: number;
  nrOrd: number;
}

export interface BatchUpdateFormParamValueDto {
  testId: number;
  keyIdx: number;
  isCalculated: boolean;
  formula: string | null;
  codeRelatedArrays: string | null;
  isRequired: boolean;
  isPublic: boolean;
  defaultValue: number | null;
  nrOrd: number;
  nrOrdCalc: number;
  hasCondition: boolean;
  condition: string | null;
  conditionNote: string | null;
  evals: FormConditionEvalDto[];
}

export interface CreateFormParamValueDto extends BatchUpdateFormParamValueDto { }

export interface UpdateFormParamValueDto extends BatchUpdateFormParamValueDto { }

export interface FormActionDto {
  commentsValidated?: string | null;
  commentsCancelled?: string | null;
}
