import type { TestDto } from '@/types/test';
import { formatTestCode, formatTestDisplayName, getTestValueTypeName } from '@/types/test';
import type { FormParamValueDto } from '@/types/form';
import type { ReceptionDetailDto } from '@/types/reception';
import type { SelectableItem, TestValueKeyDto } from '@/types/models';

export const makeTestValueKey = (testId: number, keyIdx: number): string =>
  `${testId}:${keyIdx}`;

export const parseTestValueKey = (key: string): TestValueKeyDto => {
  const [testIdStr, keyIdxStr] = key.split(':');
  return {
    testId: Number(testIdStr),
    keyIdx: Number(keyIdxStr ?? '0')
  };
};

export const buildSelectableTestValueItems = (
  allTests: TestDto[]
): SelectableItem<string>[] => {
  const items: SelectableItem<string>[] = [];
  const sortedTests = allTests
    .filter(t => !t.isParam)
    .sort((a, b) => a.nrOrd - b.nrOrd);

  for (const test of sortedTests) {
    if (test.structureTypeId === 3 && test.testValues && test.testValues.length > 0) {
      const sortedValues = [...test.testValues].sort((a, b) => a.keyIdx - b.keyIdx);
      for (const tv of sortedValues) {
        const displayName = formatTestDisplayName(test, tv.keyIdx);
        const displayCode = formatTestCode(test, tv.keyIdx);
        items.push({
          id: makeTestValueKey(test.id, tv.keyIdx),
          name: `${displayName} (${displayCode})`
        });
      }
    } else {
      const keyIdx = test.testValues?.[0]?.keyIdx ?? 0;
      const displayName = formatTestDisplayName(test, keyIdx);
      const displayCode = formatTestCode(test, keyIdx);
      items.push({
        id: makeTestValueKey(test.id, keyIdx),
        name: `${displayName} (${displayCode})`
      });
    }
  }

  return items;
};

export const collectPublicFormTestValueKeys = (
  formParamsList: FormParamValueDto[][],
  allTests: TestDto[]
): TestValueKeyDto[] => {
  const keyMap = new Map<string, TestValueKeyDto>();

  for (const params of formParamsList) {
    for (const p of params) {
      const testObj = allTests.find(t => t.id === p.testId);
      if (testObj && !testObj.isParam && p.isPublic) {
        const keyIdx = p.keyIdx ?? 0;
        const compositeKey = makeTestValueKey(p.testId, keyIdx);
        if (!keyMap.has(compositeKey)) {
          keyMap.set(compositeKey, { testId: p.testId, keyIdx });
        }
      }
    }
  }

  return Array.from(keyMap.values());
};

export const mergeTestValueKeys = (
  current: TestValueKeyDto[],
  additions: TestValueKeyDto[]
): TestValueKeyDto[] => {
  const keyMap = new Map<string, TestValueKeyDto>();
  for (const entry of current) {
    keyMap.set(makeTestValueKey(entry.testId, entry.keyIdx), entry);
  }
  for (const entry of additions) {
    keyMap.set(makeTestValueKey(entry.testId, entry.keyIdx), entry);
  }
  return Array.from(keyMap.values());
};

export const getMissingTestValueNames = (
  current: TestValueKeyDto[],
  desired: TestValueKeyDto[],
  allTests: TestDto[]
): string[] => {
  const currentSet = new Set(current.map(c => makeTestValueKey(c.testId, c.keyIdx)));
  const missingEntries = desired
    .filter(d => !currentSet.has(makeTestValueKey(d.testId, d.keyIdx)))
    .map(d => ({
      entry: d,
      test: allTests.find(t => t.id === d.testId)
    }))
    .filter((item): item is { entry: TestValueKeyDto; test: TestDto } => item.test !== undefined)
    .sort((a, b) => {
      if (a.test.nrOrd !== b.test.nrOrd) return a.test.nrOrd - b.test.nrOrd;
      return a.entry.keyIdx - b.entry.keyIdx;
    });

  return missingEntries.map(item =>
    formatTestDisplayName(item.test, item.entry.keyIdx)
  );
};

export const deduplicateTestsById = <
  T extends { id: number; name: string; structureTypeId: number }
>(
  tests: T[]
): T[] => {
  const seen = new Map<number, T>();
  for (const t of tests) {
    if (!seen.has(t.id)) {
      const displayName =
        t.structureTypeId === 3 ? t.name.split(' - ')[0] : t.name;
      seen.set(t.id, { ...t, name: displayName });
    }
  }
  return Array.from(seen.values());
};

export interface ApplicableTestOption {
  id: number;
  keyIdx: number;
  name: string;
}

export const buildApplicableTestOptions = (
  reception: Pick<ReceptionDetailDto, 'applicableTests' | 'applicableTestKeys'>,
  allTests: TestDto[]
): ApplicableTestOption[] => {
  const tests: ApplicableTestOption[] = [];
  const allowedKeys =
    reception.applicableTestKeys && reception.applicableTestKeys.length > 0
      ? new Set(reception.applicableTestKeys.map(k => makeTestValueKey(k.testId, k.keyIdx)))
      : null;

  for (const t of allTests.filter(t => reception.applicableTests.includes(t.id))) {
    if (t.structureTypeId === 3 && t.testValues && t.testValues.length > 0) {
      for (const tv of t.testValues) {
        if (allowedKeys && !allowedKeys.has(makeTestValueKey(t.id, tv.keyIdx))) continue;
        const displayName = formatTestDisplayName(t, tv.keyIdx);
        const typeName = getTestValueTypeName(t, tv.keyIdx);
        tests.push({
          id: t.id,
          keyIdx: tv.keyIdx,
          name: `${displayName} (${typeName})`
        });
      }
    } else {
      if (allowedKeys && !allowedKeys.has(makeTestValueKey(t.id, 0))) continue;
      const displayName = formatTestDisplayName(t, 0);
      const typeName = getTestValueTypeName(t, 0);
      tests.push({
        id: t.id,
        keyIdx: 0,
        name: `${displayName} (${typeName})`
      });
    }
  }

  return tests;
};
