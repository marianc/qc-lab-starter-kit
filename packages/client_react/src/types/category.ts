import type { TestValueKeyDto } from './models';

export interface CategoryDto {
  id: number;
  name: string;
  code: string;
  description: string | null;
  isObsolete: boolean;
  dateCreated: string;
  dateObsolete: string | null;
  commentsObsolete: string | null;
}

export interface CreateCategoryDto {
  name: string;
  code: string;
  description?: string | null;
}

export interface UpdateCategoryDto {
  name: string;
  code: string;
  description?: string | null;
}

export interface CategoryTestDto {
  id: number;
  keyIdx: number;
  name: string;
  code: string;
  typeId: number;
  structureTypeId: number;
  typeName: string;
  nrOrd: number;
}

export interface UpdateCategoryTestsDto {
  tests: TestValueKeyDto[];
}
