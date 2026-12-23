using System;
using System.Collections.Generic;

namespace QCLab.Models;

/// <summary>
/// Header/certificate-level traceability records for supplier Certified Reference Material (CRM) lots and analytical tests. Paired with reagent_supplier_lot_test_values for certified values and uncertainties.
/// </summary>
public partial class ReagentSupplierLotCertTest
{
    /// <summary>
    /// Primary key and foreign key referencing public.reagent_supplier_lots(control_code_id). Identifies the supplier CRM reagent lot.
    /// </summary>
    public long ControlCodeId { get; set; }

    /// <summary>
    /// Primary key and foreign key referencing public.tests(id). The analytical property or analyte certified on the supplier CoA.
    /// </summary>
    public long TestId { get; set; }

    /// <summary>
    /// Formal metrological traceability text transcribed from the CoA (e.g., &apos;Traceable to NIST SRM 84k&apos;).
    /// </summary>
    public string? TraceabilityStatement { get; set; }

    public virtual ReagentSupplierLot ControlCode { get; set; } = null!;

    public virtual ICollection<ReagentSupplierLotTestValue> ReagentSupplierLotTestValues { get; set; } = new List<ReagentSupplierLotTestValue>();

    public virtual Test Test { get; set; } = null!;
}
