export type WorksheetValueType = 'integer' | 'real' | 'boolean' | 'enum';
export type WorksheetStructureTypeId = 1 | 2 | 3; // 1 = scalar, 2 = array, 3 = dictionary
export type WorksheetPrimitiveValue = number | string | boolean | null;
export type WorksheetValue = WorksheetPrimitiveValue | WorksheetPrimitiveValue[];

export interface WorksheetDictionary {
  name: string;
  code: string;
  description?: string | null;
  for_certification: boolean;
}

export interface WorksheetTestItem {
  id: string; // client-side temporary unique id
  name: string;
  code: string;
  description?: string | null;
  measurement_unit: string;
  value_type: WorksheetValueType;
  enums?: string[] | null;
  structure_type_id: WorksheetStructureTypeId;
  is_array: boolean;
  dictionary_code?: string | null;
  dictionary_name?: string | null;
  dictionary_description?: string | null;
  key?: string | null;
  note?: string | null;
  for_certification: boolean;
  formula?: string | null;
  formula_dependencies?: string | null;
  nr_ord_calc: number;
  value?: WorksheetValue;
  code_related_arrays?: string | null;
  condition?: string | null;
  condition_note?: string | null;
  is_conforming_condition: boolean | null;
  conforming_results?: (boolean | null)[];
}

export const getStructureTypeLabel = (structureTypeId: number): string => {
  switch (structureTypeId) {
    case 2:
      return 'array';
    case 3:
      return 'dictionary';
    default:
      return 'scalar';
  }
};

export const formatWorksheetValue = (item: {
  value?: WorksheetValue;
  value_type?: string;
  enums?: string[] | null;
  is_array?: boolean;
}): string => {
  if (item.value === null || item.value === undefined) return "-";
  
  if (item.value_type === 'enum' && item.enums && item.enums.length > 0) {
    if (Array.isArray(item.value)) {
      return item.value.map(v => {
        const num = Number(v);
        if (!isNaN(num) && num >= 1 && num <= item.enums!.length) {
          return item.enums![num - 1];
        }
        return String(v);
      }).join(", ");
    } else {
      const num = Number(item.value);
      if (!isNaN(num) && num >= 1 && num <= item.enums.length) {
        return item.enums[num - 1];
      }
      return String(item.value);
    }
  }

  if (item.value_type === 'boolean') {
    const formatBool = (v: any) => {
      if (v === true || v === 1 || v === '1' || v === 1.0 || v === 'true') return 'Yes';
      if (v === false || v === 0 || v === '0' || v === 0.0 || v === 'false') return 'No';
      return String(v);
    };
    if (Array.isArray(item.value)) {
      return item.value.map(formatBool).join(", ");
    }
    return formatBool(item.value);
  }

  if (Array.isArray(item.value)) {
    return item.value.join(", ");
  }
  return String(item.value);
};
