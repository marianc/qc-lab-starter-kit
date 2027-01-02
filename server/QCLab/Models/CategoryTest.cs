using System;
using System.Collections.Generic;

namespace QCLab.Models;

/// <summary>
/// Many-to-many junction table associating laboratory test definitions with material categories. Defines the standard battery of tests applicable to an entire category. When creating a Category Verification sample reception (CategoryVerificationDialog.tsx), selecting a category dynamically pre-populates the list of available tests from this table.
/// </summary>
public partial class CategoryTest
{
    /// <summary>
    /// Primary key and foreign key referencing public.categories(id). The material category receiving the test assignment.
    /// </summary>
    public long CategoryId { get; set; }

    /// <summary>
    /// Primary key and foreign key referencing public.tests(id). The analytical test assigned to the category.
    /// </summary>
    public long TestId { get; set; }

    /// <summary>
    /// Primary key and foreign key component referencing public.test_values(test_id, key_idx).
    /// </summary>
    public int KeyIdx { get; set; }

    public virtual Category Category { get; set; } = null!;

    public virtual Test Test { get; set; } = null!;

    public virtual TestValue TestValue { get; set; } = null!;
}
