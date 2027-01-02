using System;
using System.Collections.Generic;

namespace QCLab.Models;

public partial class TestValue
{
    public long TestId { get; set; }

    public int KeyIdx { get; set; }

    public string Key { get; set; } = null!;

    public string? Note { get; set; }

    /// <summary>
    /// Foreign key referencing public.value_types(id). Specifies whether results are stored as integer (1), real (2), boolean (3), or enum (4). Locked from editing if is_form_validated is true.
    /// </summary>
    public long TypeId { get; set; }

    /// <summary>
    /// Discrete lookup choice options for enum-type analytical tests (value_types.id = 4). When creating a new enum test in TestDialog.tsx, the analyst must supply at least two unique items (parsed from enumListString by newline, comma, or semicolon). Individual items can be added or edited via TestEnumDialog.tsx.
    /// </summary>
    public List<string>? Enums { get; set; }

    /// <summary>
    /// Foreign key referencing public.units(id) (nullable). Identifies the default unit of measure associated with this test&apos;s results.
    /// </summary>
    public long? UnitId { get; set; }

    /// <summary>
    /// Expanded relative measurement uncertainty percentage (NUMERIC(5,2), e.g., 3.00 for ±3.00%). Used by the reporting engine to calculate absolute expanded measurement uncertainty: U = (value * relative_uncertainty_pct / 100). Editable only when for_certification is true; automatically cleared to NULL when for_certification is false.
    /// </summary>
    public decimal? RelativeUncertaintyPct { get; set; }

    /// <summary>
    /// Default coverage factor k (NUMERIC(3,1), typically 2.0 corresponding to approximately 95% level of confidence under a normal distribution). Used in accordance with ISO/IEC 17025 and GUM (Guide to the Expression of Uncertainty in Measurement). Cleared to NULL when for_certification is false.
    /// </summary>
    public decimal? DefaultCoverageFactorK { get; set; }

    public virtual ICollection<CategoryTest> CategoryTests { get; set; } = new List<CategoryTest>();

    public virtual ICollection<FormConditionEval> FormConditionEvals { get; set; } = new List<FormConditionEval>();

    public virtual ICollection<FormParamValue> FormParamValues { get; set; } = new List<FormParamValue>();

    public virtual ICollection<MaterialTest> MaterialTests { get; set; } = new List<MaterialTest>();

    public virtual ICollection<ReceptionTest> ReceptionTests { get; set; } = new List<ReceptionTest>();

    public virtual ICollection<SpecTestEval> SpecTestEvals { get; set; } = new List<SpecTestEval>();

    public virtual ICollection<SpecTest> SpecTests { get; set; } = new List<SpecTest>();

    public virtual Test Test { get; set; } = null!;

    public virtual ValueType Type { get; set; } = null!;

    public virtual Unit? Unit { get; set; }
}
