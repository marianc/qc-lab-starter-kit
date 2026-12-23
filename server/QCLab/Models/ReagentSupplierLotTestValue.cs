using System;
using System.Collections.Generic;

namespace QCLab.Models;

/// <summary>
/// Certified reference parameter values (and replicates/entries via idx) transcribed from manufacturer Certificates of Analysis (CoA) for Certified Reference Materials (CRMs).
/// </summary>
public partial class ReagentSupplierLotTestValue
{
    /// <summary>
    /// Primary key and foreign key referencing public.control_codes(id). Identifies the supplier CRM reagent lot.
    /// </summary>
    public long ControlCodeId { get; set; }

    /// <summary>
    /// Primary key and foreign key referencing public.tests(id). The analytical property or analyte certified on the supplier CoA.
    /// </summary>
    public long TestId { get; set; }

    /// <summary>
    /// Primary key component. Zero-based entry or replicate index (defaults to 0) distinguishing multiple certified values for the same lot and test.
    /// </summary>
    public int Idx { get; set; }

    /// <summary>
    /// Certified reference numerical value stated on the manufacturer CoA (e.g., 99.98% purity, 0.1002 N titer).
    /// </summary>
    public decimal Value { get; set; }

    /// <summary>
    /// Stated expanded measurement uncertainty U from the manufacturer certificate (e.g., 0.05).
    /// </summary>
    public decimal? UncertaintyValue { get; set; }

    /// <summary>
    /// Coverage factor k stated on the certificate (typically 2.0 for approx. 95% confidence interval).
    /// </summary>
    public decimal? CoverageFactorK { get; set; }

    public virtual ReagentSupplierLotCertTest ReagentSupplierLotCertTest { get; set; } = null!;

    public virtual Test Test { get; set; } = null!;
}
