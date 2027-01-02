using System;
using System.Collections.Generic;

namespace QCLab.Models;

/// <summary>
/// Many-to-many junction table associating candidate analytical tests with a material. Represents the universe of tests that can be configured on specifications or performed on samples of this material. Restricted to non-parameter tests (is_param = false).
/// </summary>
public partial class MaterialTest
{
    /// <summary>
    /// Primary key and foreign key referencing public.materials(id). The material to which the test is assigned.
    /// </summary>
    public long MaterialId { get; set; }

    /// <summary>
    /// Primary key and foreign key referencing public.tests(id). The analytical test eligible to be performed on the material.
    /// </summary>
    public long TestId { get; set; }

    /// <summary>
    /// Primary key and foreign key component referencing public.test_values(test_id, key_idx).
    /// </summary>
    public int KeyIdx { get; set; }

    public virtual Material Material { get; set; } = null!;

    public virtual Test Test { get; set; } = null!;

    public virtual TestValue TestValue { get; set; } = null!;
}
