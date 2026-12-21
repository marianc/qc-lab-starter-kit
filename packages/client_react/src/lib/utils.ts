export const formatDate = (dateString?: string | null): string => {
  if (!dateString) return '';
  const date = new Date(dateString);
  if (isNaN(date.getTime())) return '';
  
  const day = String(date.getDate()).padStart(2, '0');
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const year = date.getFullYear();
  
  return `${day}.${month}.${year}`;
};

export interface EnumItem {
  value: number;
  name: string;
}

export const getEnumItems = (enums?: any[] | null): EnumItem[] => {
  if (!enums) return [];
  return enums.map((item, index) => {
    if (typeof item === 'object' && item !== null) {
      return {
        value: typeof item.value === 'number' ? item.value : index + 1,
        name: typeof item.name === 'string' ? item.name : String(item.name || item.toString?.() || '')
      };
    }
    return { value: index + 1, name: String(item) };
  });
};

export const cleanNumeric = (val: any): any => {
  if (val === null || val === undefined) return null;
  if (Array.isArray(val)) return val.map(v => v === null ? null : (v === "" ? null : Number(v)));
  if (typeof val === 'object') {
    const cleaned: Record<string, any> = {};
    Object.entries(val).forEach(([k, v]) => {
      cleaned[k] = v === null || v === undefined || v === "" ? null : (isNaN(Number(v)) ? v : Number(v));
    });
    return cleaned;
  }
  if (val === "") return null;
  const num = Number(val);
  return isNaN(num) ? val : num;
};
