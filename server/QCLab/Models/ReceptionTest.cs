using System;
using System.Collections.Generic;

namespace QCLab.Models;

/// <summary>
/// Many-to-many junction table recording the analytical test value definitions assigned to a specific sample reception. For Certification receptions, populated automatically with all active tests from the material&apos;s submitted specification; for Verification receptions, populated from user selection in VerificationDialog.tsx; for Category Verification, populated from category_tests in CategoryVerificationDialog.tsx.
/// </summary>
public partial class ReceptionTest
{
    /// <summary>
    /// Primary key and foreign key referencing public.receptions(id). The sample reception receiving the test assignments.
    /// </summary>
    public long ReceptionId { get; set; }

    /// <summary>
    /// Primary key and foreign key referencing public.tests(id). The analytical test scheduled to be performed on the sample.
    /// </summary>
    public long TestId { get; set; }

    /// <summary>
    /// Primary key and foreign key component referencing public.test_values(test_id, key_idx).
    /// </summary>
    public int KeyIdx { get; set; }

    public virtual Reception Reception { get; set; } = null!;

    public virtual Test Test { get; set; } = null!;

    public virtual TestValue TestValue { get; set; } = null!;
}
