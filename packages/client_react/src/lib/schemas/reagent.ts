import { z } from 'zod';

export const reagentSchema = z.object({
  id: z.number(),
  name: z.string().min(3, "Name must be between 3 and 65 characters.").max(65, "Name must be between 3 and 65 characters."),
  code: z.string().min(2, "Code must be between 2 and 5 characters.").max(15, "Code must be between 2 and 15 characters.").regex(/^[A-Z][A-Z0-9]*$/, "Code must start with a letter and contain only uppercase alphanumeric characters."),
  description: z.string().optional().nullable(),
  normId: z.any(),
  isCertifiedReference: z.boolean(),
  casNumber: z.string().max(20).optional().nullable(),
  isObsolete: z.boolean(),
});

export const supplierLotSchema = z.object({
  controlCode: z.string().min(1, "Control code is required.").max(50),
  catalogNumber: z.string().max(50).optional().nullable(),
  supplierId: z.any().optional().nullable(),
  supplierName: z.string().max(100, 'Supplier name must be maximum 100 characters').optional().nullable(),
  manufacturerLotNumber: z.string().min(1, "Manufacturer lot number is required.").max(50),
  certificateOfAnalysisRef: z.string().max(255).optional().nullable(),
  comments: z.string().max(255).optional().nullable(),
  statusId: z.number().min(1, "Status is required."),
  quantity: z.number().min(0, "Quantity must be greater than or equal to 0."),
  unitId: z.any(),
  expirationDate: z.string().min(1, "Expiration date is required.")
}).refine(data => (data.supplierId !== undefined && data.supplierId !== null && data.supplierId !== '') || (data.supplierName && data.supplierName.trim().length > 0), {
  message: "Please select an existing supplier or enter a new one.",
  path: ["supplierId"]
});

export const productionLotSchema = z.object({
  controlCode: z.string().min(1, "Control code is required.").max(50),
  producedByUserId: z.any(),
  statusId: z.number().min(1, "Status is required."),
  quantity: z.number().min(0, "Quantity must be greater than or equal to 0."),
  unitId: z.any(),
  expirationDate: z.string().min(1, "Expiration date is required."),
  ingredientControlCodeIds: z.array(z.number()).min(1, "At least one reagent must be selected.")
});

const isValidNumericString = (val: string): boolean => {
  const trimmed = val.trim();
  if (trimmed === '') return false;
  return !Number.isNaN(Number(trimmed));
};

export const supplierLotTestValueItemSchema = z.object({
  idx: z.number().int().min(0),
  key: z.string().optional(),
  note: z.string().nullable().optional(),
  typeId: z.number(),
  unitName: z.string().nullable().optional(),
  value: z.string(),
  uncertaintyValue: z.string(),
  coverageFactorK: z.string(),
});

export const supplierLotCertTestSchema = z.object({
  testId: z.number().min(1, 'Test is required.'),
  structureTypeId: z.number(),
  traceabilityStatement: z.string().max(500, 'Traceability statement must be at most 500 characters.').nullable().optional(),
  values: z.array(supplierLotTestValueItemSchema),
}).superRefine((data, ctx) => {
  if (data.testId < 1) {
    return;
  }

  const validateNumericField = (raw: string, path: (string | number)[], label: string, integerOnly = false) => {
    const trimmed = raw.trim();
    if (trimmed === '') return;
    const num = Number(trimmed);
    if (Number.isNaN(num)) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: `${label} must be a valid number.`,
        path,
      });
    } else if (integerOnly && !Number.isInteger(num)) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: `${label} must be an integer.`,
        path,
      });
    }
  };

  if (data.structureTypeId === 3) {
    let filledCount = 0;
    data.values.forEach((item, index) => {
      const hasValue = item.value.trim() !== '';
      if (hasValue) {
        filledCount += 1;
        if (!isValidNumericString(item.value)) {
          ctx.addIssue({
            code: z.ZodIssueCode.custom,
            message: 'Value must be a valid number.',
            path: ['values', index, 'value'],
          });
        } else if (item.typeId === 1 && !Number.isInteger(Number(item.value.trim()))) {
          ctx.addIssue({
            code: z.ZodIssueCode.custom,
            message: 'Value must be an integer.',
            path: ['values', index, 'value'],
          });
        }
        validateNumericField(item.uncertaintyValue, ['values', index, 'uncertaintyValue'], 'Uncertainty');
        validateNumericField(item.coverageFactorK, ['values', index, 'coverageFactorK'], 'Coverage factor');
      } else {
        if (item.uncertaintyValue.trim() !== '' || item.coverageFactorK.trim() !== '') {
          ctx.addIssue({
            code: z.ZodIssueCode.custom,
            message: 'Value is required when uncertainty or coverage factor is provided.',
            path: ['values', index, 'value'],
          });
        }
      }
    });

    if (filledCount < 2) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: 'At least 2 dictionary item values are required.',
        path: ['values'],
      });
    }
  } else {
    const first = data.values[0];
    if (!first || first.value.trim() === '') {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: 'Value is required.',
        path: ['values', 0, 'value'],
      });
      return;
    }

    if (!isValidNumericString(first.value)) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: 'Value must be a valid number.',
        path: ['values', 0, 'value'],
      });
    } else if (first.typeId === 1 && !Number.isInteger(Number(first.value.trim()))) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: 'Value must be an integer.',
        path: ['values', 0, 'value'],
      });
    }

    validateNumericField(first.uncertaintyValue, ['values', 0, 'uncertaintyValue'], 'Uncertainty');
    validateNumericField(first.coverageFactorK, ['values', 0, 'coverageFactorK'], 'Coverage factor');
  }
});

export type SupplierLotTestValueItemFormValues = z.infer<typeof supplierLotTestValueItemSchema>;
export type SupplierLotCertTestFormValues = z.infer<typeof supplierLotCertTestSchema>;
