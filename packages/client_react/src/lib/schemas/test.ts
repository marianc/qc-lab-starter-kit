import { z } from 'zod';

export const testEnumSchema = z.object({
  testId: z.number(),
  value: z.number().int(),
  name: z.string().min(1).max(50),
  nrOrd: z.number().int(),
  originalValue: z.number().optional().nullable(),
});

export const testValueSchema = z.object({
  idx: z.number().int().optional(),
  key: z.string().max(50, "Key must be at most 50 characters.").optional().nullable(),
  note: z.string().max(35, "Note must be at most 35 characters.").optional().nullable(),
  typeId: z.coerce.number().min(1, "Value Type is required."),
  enums: z.array(z.string()).optional().nullable(),
  enumListString: z.string().optional().nullable(),
  unitId: z.any().optional().nullable(),
  relativeUncertaintyPct: z.coerce.number().optional().nullable(),
  defaultCoverageFactorK: z.coerce.number().optional().nullable(),
});

export const testSchema = z.object({
  id: z.number(),
  name: z.string().min(3).max(65),
  code: z.string().min(2).max(50).regex(/^(?!.*__)[a-zA-Z][a-zA-Z0-9_]*[a-zA-Z0-9]$/, "Code must start with a letter, end with an alphanumeric character, contain only alphanumeric characters and underscores, and cannot have consecutive underscores."),
  description: z.string().optional().nullable(),
  typeId: z.coerce.number().optional().nullable(),
  structureTypeId: z.coerce.number().min(1).max(3),
  isParam: z.boolean(),
  forEnvironmentalControl: z.boolean(),
  forCertification: z.boolean(),
  relativeUncertaintyPct: z.coerce.number().optional().nullable(),
  defaultCoverageFactorK: z.coerce.number().optional().nullable(),
  forCertifiedReference: z.boolean(),
  unitId: z.any().optional().nullable(),
  normId: z.any(),
  normRef: z.string().max(50).optional().nullable(),
  sopId: z.any(),
  nrOrd: z.number().int(),
  enumListString: z.string().optional().nullable(),
  testValues: z.array(testValueSchema),
}).superRefine((data, ctx) => {
  const codeRegex = /^(?!.*__)[a-zA-Z][a-zA-Z0-9_]*[a-zA-Z0-9]$/;
  const keyRegex = /^(?!.*__)(?:[a-zA-Z]|[a-zA-Z][a-zA-Z0-9_]*[a-zA-Z0-9])$/;

  if (data.structureTypeId === 1 || data.structureTypeId === 2) {
    if (!data.testValues || data.testValues.length !== 1) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: "Scalar and Array structure types require exactly 1 test value.",
        path: ["testValues"]
      });
    } else {
      const tv = data.testValues[0];
      if (!tv.typeId || tv.typeId < 1) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "Value Type is required.",
          path: ["testValues", 0, "typeId"]
        });
      }
      if (Number(tv.typeId) === 4) {
        if (!tv.enumListString || tv.enumListString.trim() === '') {
          ctx.addIssue({
            code: z.ZodIssueCode.custom,
            message: "Enum List is required for Enumeration type.",
            path: ["testValues", 0, "enumListString"]
          });
        } else {
          const items = tv.enumListString.split(/[\n\r,;]+/).map(s => s.trim()).filter(s => s !== '');
          const uniqueItems = Array.from(new Set(items));
          if (uniqueItems.length < 2) {
            ctx.addIssue({
              code: z.ZodIssueCode.custom,
              message: "At least 2 unique enum items are required.",
              path: ["testValues", 0, "enumListString"]
            });
          }
        }
      }
    }
  } else if (data.structureTypeId === 3) {
    if (!data.testValues || data.testValues.length < 2) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        message: "Dictionary structure type requires at least 2 test values.",
        path: ["testValues"]
      });
    }
    const keys = new Set<string>();
    data.testValues?.forEach((tv, index) => {
      if (!tv.key || tv.key.trim() === '') {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "Key is required.",
          path: ["testValues", index, "key"]
        });
      } else if (tv.key.length > 50) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "Key must be at most 50 characters.",
          path: ["testValues", index, "key"]
        });
      } else if (!keyRegex.test(tv.key)) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "Key must start with a letter, end with an alphanumeric character, contain only alphanumeric characters and underscores, and cannot have consecutive underscores.",
          path: ["testValues", index, "key"]
        });
      } else if (keys.has(tv.key)) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "Key must be unique.",
          path: ["testValues", index, "key"]
        });
      } else {
        keys.add(tv.key);
      }

      if (!tv.note || tv.note.trim() === '') {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "Note is required.",
          path: ["testValues", index, "note"]
        });
      } else if (tv.note.length > 35) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "Note must be at most 35 characters.",
          path: ["testValues", index, "note"]
        });
      }

      if (!tv.typeId || tv.typeId < 1) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "Value Type is required.",
          path: ["testValues", index, "typeId"]
        });
      } else if (Number(tv.typeId) === 4) {
        if (!tv.enumListString || tv.enumListString.trim() === '') {
          ctx.addIssue({
            code: z.ZodIssueCode.custom,
            message: "Enum List is required for Enumeration type.",
            path: ["testValues", index, "enumListString"]
          });
        } else {
          const items = tv.enumListString.split(/[\n\r,;]+/).map(s => s.trim()).filter(s => s !== '');
          const uniqueItems = Array.from(new Set(items));
          if (uniqueItems.length < 2) {
            ctx.addIssue({
              code: z.ZodIssueCode.custom,
              message: "At least 2 unique enum items are required.",
              path: ["testValues", index, "enumListString"]
            });
          }
        }
      }
    });
  } else {
    data.testValues?.forEach((tv, index) => {
      if (tv.key && tv.key.length > 50) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "Key must be at most 50 characters.",
          path: ["testValues", index, "key"]
        });
      }
      if (tv.note && tv.note.length > 35) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: "Note must be at most 35 characters.",
          path: ["testValues", index, "note"]
        });
      }
    });
  }
});
