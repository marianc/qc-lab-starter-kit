export interface SelectableItem<T extends string | number = number> {
  id: T;
  name: string;
}

export interface TestValueKeyDto {
  testId: number;
  keyIdx: number;
}

export interface IdDto {
  id: number;
}

export interface ToggleObsoleteDto {
  isObsolete: boolean;
  comments?: string | null;
}
