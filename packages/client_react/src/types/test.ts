export interface FormParamValueEnumDto {
  testId: number;
  value: number;
  name: string;
}

export interface TestValueDto {
  keyIdx: number;
  key: string;
  note?: string | null;
  typeId: number;
  typeName?: string;
  enums?: string[] | null;
  enumListString?: string | null;
  unitId?: number | null;
  unitName?: string | null;
  relativeUncertaintyPct?: number | null;
  defaultCoverageFactorK?: number | null;
}

export interface TestDto {
  id: number;
  name: string;
  code: string;
  description?: string | null;
  structureTypeId: number;
  structureTypeName: string;
  isParam: boolean;
  forEnvironmentalControl: boolean;
  forCertification: boolean;
  forCertifiedReference: boolean;
  normId?: number | null;
  normRef?: string | null;
  sopId?: number | null;
  isFormValidated: boolean;
  dateFormValidated?: string | null;
  nrOrd: number;
  dateCreated?: string | null;
  isObsolete: boolean;
  dateObsolete?: string | null;
  commentsObsolete?: string | null;
  testValues?: TestValueDto[];
}

// Reusable helper functions for TestDto
export const isScalarTest = (test?: TestDto | null): boolean => test?.structureTypeId === 1;
export const isArrayTest = (test?: TestDto | null): boolean => test?.structureTypeId === 2;
export const isDictionaryTest = (test?: TestDto | null): boolean => test?.structureTypeId === 3;

export const getFirstTestValue = (test?: TestDto | null): TestValueDto | undefined => test?.testValues?.[0];

export const getTestTypeId = (test?: TestDto | null): number | undefined => getFirstTestValue(test)?.typeId;
export const getTestTypeName = (test?: TestDto | null): string => {
  const first = getFirstTestValue(test);
  const typeName = first?.typeName || '';
  if (test?.structureTypeId === 2) return `[${typeName}]`;
  if (test?.structureTypeId === 3) return `{${typeName}}`;
  return typeName;
};
export const getTestUnitId = (test?: TestDto | null): number | null | undefined => getFirstTestValue(test)?.unitId;
export const getTestUnitName = (test?: TestDto | null): string | null | undefined => getFirstTestValue(test)?.unitName;
export const getTestEnums = (test?: TestDto | null): string[] | null | undefined => getFirstTestValue(test)?.enums;
export const getTestRelativeUncertainty = (test?: TestDto | null): number | null | undefined => getFirstTestValue(test)?.relativeUncertaintyPct;
export const getTestCoverageFactor = (test?: TestDto | null): number | null | undefined => getFirstTestValue(test)?.defaultCoverageFactorK;

export const getTestValueTypeId = (test?: TestDto | null, keyIdx: number = 0): number | undefined => {
  if (!test) return undefined;
  const tv = test.testValues?.find(v => v.keyIdx === keyIdx) || test.testValues?.[keyIdx] || getFirstTestValue(test);
  return tv?.typeId;
};

export const getTestValueEnums = (test?: TestDto | null, keyIdx: number = 0): string[] | null | undefined => {
  if (!test) return undefined;
  const tv = test.testValues?.find(v => v.keyIdx === keyIdx) || test.testValues?.[keyIdx] || getFirstTestValue(test);
  return tv?.enums;
};

export const getTestValueTypeName = (test?: TestDto | null, keyIdx: number = 0): string => {
  if (!test) return '';
  const tv = test.testValues?.find(v => v.keyIdx === keyIdx) || test.testValues?.[keyIdx] || getFirstTestValue(test);
  const typeName = tv?.typeName || '';
  if (test.structureTypeId === 2) return `[${typeName}]`;
  if (test.structureTypeId === 3) return `{${typeName}}`;
  return typeName;
};

export const formatTestDisplayName = (test?: TestDto | null, keyIdx: number = 0): string => {
  if (!test) return '';
  const tv = test.testValues?.find(v => v.keyIdx === keyIdx) || test.testValues?.[keyIdx];
  if (test.structureTypeId === 3 && tv && tv.note) {
    return `${test.name} - ${tv.note}`;
  }
  return `${test.name}`;
};

export const getTestDisplayLabel = (allTests: TestDto[], testId: number, keyIdx: number = 0): string => {
  const test = allTests.find(t => t.id === testId);
  if (!test) return 'Unknown';
  const displayName = formatTestDisplayName(test, keyIdx);
  const typeName = getTestValueTypeName(test, keyIdx);
  return `${displayName} (${typeName})`;
};

export const formatTestCode = (test?: TestDto | null, keyIdx: number = 0): string => {
  if (!test) return '';
  const tv = test.testValues?.find(v => v.keyIdx === keyIdx) || test.testValues?.[keyIdx];
  if (test.structureTypeId === 3 && tv && tv.key) {
    return `${test.code}_${tv.key}`;
  }
  return test.code;
};

export const formatTestNameWithUnit = (test?: TestDto | null, keyIdx: number = 0, fallbackName: string = '', explicitUnitName?: string | null): string => {
  const displayName = test ? formatTestDisplayName(test, keyIdx) : fallbackName.replace(/[:\s]+$/, '');
  const tv = test?.testValues?.find(v => v.keyIdx === keyIdx) || test?.testValues?.[keyIdx] || getFirstTestValue(test);
  const unitName = explicitUnitName !== undefined && explicitUnitName !== null ? explicitUnitName : tv?.unitName;
  const unitStr = unitName && unitName.trim() !== '' ? `[${unitName}]` : '[-]';
  const cleanName = displayName.replace(/\s*\([^)]+\)$/, '').replace(/[:\s]+$/, '');
  return `${cleanName} ${unitStr}`;
};

export const formatTestLabelWithUnit = (test?: TestDto | null, keyIdx: number = 0, fallbackLabel: string = '', explicitUnitName?: string | null): string => {
  const nameWithUnit = formatTestNameWithUnit(test, keyIdx, fallbackLabel, explicitUnitName);
  if (!nameWithUnit) return '';
  return nameWithUnit.endsWith(':') ? nameWithUnit : `${nameWithUnit}:`;
};

export interface CreateTestDto {
  name: string;
  code: string;
  description?: string | null;
  structureTypeId: number;
  isParam: boolean;
  forEnvironmentalControl: boolean;
  forCertification: boolean;
  forCertifiedReference: boolean;
  normId?: number | null;
  normRef?: string | null;
  sopId?: number | null;
  nrOrd: number;
  isObsolete: boolean;
  testValues?: TestValueDto[];
}

export interface UpdateTestDto extends CreateTestDto {}

export interface ReorderTestDto {
  id: number;
  nrOrd: number;
}

export interface TestEquipmentDto {
  id: number;
  equipmentCode: string;
  name: string;
  serialNumber?: string | null;
  status?: string | null;
}

export interface UpdateTestEquipmentsDto {
  equipmentIds: number[];
}

export interface TestReagentDto {
  id: number;
  code: string;
  name: string;
  casNumber?: string | null;
}

export interface UpdateTestReagentsDto {
  materialIds: number[];
}

export interface ValueTypeDto {
  id: number;
  name: string;
}

export interface TestStructureTypeDto {
  id: number;
  name: string;
}
