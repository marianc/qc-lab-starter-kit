import type { TestValueKeyDto } from './models';

export interface SpecTestEvalDto {
  id: number;
  keyIdx: number;
  value: number;
  result: number | null;
  expectedResult: number;
  isMatch: boolean;
  note: string | null;
}

export interface SpecTestDto {
  testId: number;
  keyIdx: number;
  testName: string;
  unitName: string | null;
  nrOrd: number;
  condition: string;
  conditionNote: string;
  useUncertainty: boolean;
  testFrequency: number;
  evals: SpecTestEvalDto[];
}

export interface SpecDto {
  id: number;
  materialId: number;
  materialName: string;
  normName: string | null;
  dateSubmitted: string | null;
  dateCancelled: string | null;
  isSubmitted: boolean;
  specReplacedId: number | null;
  status: string;
  // For detailed view
  userSubmittedTag: string | null;
  userCancelledTag: string | null;
  commentsSubmitted: string | null;
  commentsCancelled: string | null;
  tests?: SpecTestDto[];
  applicableTests: number[] | null;
  applicableTestKeys?: TestValueKeyDto[] | null;
  certifiedTests: number[] | null;
}

export interface CreateSpecDto {
  materialId: number;
  commentsSubmitted: string | null;
}

export interface UpdateSpecDto {
  materialId: number;
  commentsSubmitted: string | null;
}

export interface CreateSpecTestDto {
  testId: number;
  keyIdx: number;
  condition: string;
  conditionNote: string;
  useUncertainty: boolean;
  testFrequency: number;
  evals: SpecTestEvalDto[];
}

export interface UpdateSpecTestDto {
  condition: string;
  conditionNote: string;
  useUncertainty: boolean;
  testFrequency: number;
  evals: SpecTestEvalDto[];
}

export interface SpecActionDto {
  commentsSubmitted: string | null; // for submit
  commentsCancelled: string | null; // for cancel
}
