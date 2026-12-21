using System;
using System.Collections.Generic;

namespace QCLab.Models;

/// <summary>
/// Lookup table defining test structure types (1 = scalar, 2 = array, 3 = dictionary).
/// </summary>
public partial class TestStructureType
{
    public long Id { get; set; }

    public string Name { get; set; } = null!;

    public virtual ICollection<Test> Tests { get; set; } = new List<Test>();
}
