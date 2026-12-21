import { z } from 'zod';

const codeRegex = /^(?!.*__)[a-zA-Z][a-zA-Z0-9_]*[a-zA-Z0-9]$/;
const relatedArrayRegex = /^[a-zA-Z][a-zA-Z0-9_]*$/;

export const worksheetTestSchema = z.object({
  name: z.string().max(50, "Name cannot exceed 50 characters").optional().default(''),
  code: z.string().max(50, "Code cannot exceed 50 characters").optional().default(''),
  description: z.string().optional().nullable(),
  measurement_unit: z.string().max(50, "Measurement unit cannot exceed 50 characters"),
  value_type: z.enum(['integer', 'real', 'boolean', 'enum'], {
    message: "Please select a value type"
  }),
  enumListString: z.string().optional().nullable(),
  structure_type_id: z.union([z.literal(1), z.literal(2), z.literal(3)]),
  dictionary_name: z.string().max(50, "Dictionary name cannot exceed 50 characters").optional().nullable(),
  dictionary_code: z.string().max(50, "Dictionary code cannot exceed 50 characters").optional().nullable(),
  dictionary_description: z.string().optional().nullable(),
  key: z.string().max(50, "Key cannot exceed 50 characters").optional().nullable(),
  note: z.string().max(20, "Note cannot exceed 20 characters").optional().nullable(),
  for_certification: z.boolean(),
  formula: z.string().optional().nullable(),
  code_related_arrays: z.string().max(50).optional().nullable().refine((val) => !val || val === '' || relatedArrayRegex.test(val), "Must start with a letter followed by letters, numbers and underscores"),
  condition: z.string().optional().nullable(),
  condition_note: z.string().max(150, "Condition note cannot exceed 150 characters").optional().nullable()
}).superRefine((data, ctx) => {
  if (data.structure_type_id === 3) {
    if (!data.dictionary_name || data.dictionary_name.trim().length < 3) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: "Dictionary name must be at least 3 characters long",
        path: ["dictionary_name"]
      });
    }
    if (!data.dictionary_code || data.dictionary_code.trim().length < 2) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: "Dictionary code must be at least 2 characters long",
        path: ["dictionary_code"]
      });
    } else if (!codeRegex.test(data.dictionary_code.trim())) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: "Dictionary code must start with a letter, end with an alphanumeric character, contain only alphanumeric characters and underscores, and cannot have consecutive underscores.",
        path: ["dictionary_code"]
      });
    }
    if (!data.key || data.key.trim().length < 1) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: "Dictionary key is required",
        path: ["key"]
      });
    } else if (!relatedArrayRegex.test(data.key.trim())) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: "Key must start with a letter followed by letters, numbers and underscores",
        path: ["key"]
      });
    }
  } else {
    if (!data.name || data.name.trim().length < 3) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: "Name must be at least 3 characters long",
        path: ["name"]
      });
    }
    if (!data.code || data.code.trim().length < 2) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: "Code must be at least 2 characters long",
        path: ["code"]
      });
    } else if (!codeRegex.test(data.code.trim())) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: "Code must start with a letter, end with an alphanumeric character, contain only alphanumeric characters and underscores, and cannot have consecutive underscores.",
        path: ["code"]
      });
    }
  }
}).refine((data) => {
  if (data.value_type === 'enum') {
    if (!data.enumListString || data.enumListString.trim() === '') return false;
    const items = data.enumListString.split(/[\n\r,;]+/).map(s => s.trim()).filter(s => s !== '');
    if (items.length < 2) return false;
    if (items.some(item => item.length < 2 || item.length > 50)) return false;
  }
  return true;
}, {
  message: "Enum value type requires at least two items (2-50 characters each) separated by new line, comma or semicolon.",
  path: ["enumListString"]
}).refine((data) => {
  if (data.for_certification && (!data.condition || data.condition.trim() === '')) {
    return false;
  }
  return true;
}, {
  message: "Condition is required when For Certification is enabled.",
  path: ["condition"]
}).refine((data) => {
  if (data.condition && data.condition.trim() !== '') {
    if (!data.condition_note || data.condition_note.trim().length < 3) {
      return false;
    }
  }
  return true;
}, {
  message: "Condition note must be at least 3 characters when condition formula is present.",
  path: ["condition_note"]
});
