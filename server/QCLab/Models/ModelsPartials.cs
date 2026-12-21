using System;
using System.Collections.Generic;
using System.Linq;

namespace QCLab.Models;

/// <summary>
/// Master analytical test definition and calculation parameter dictionary. Defines physical, chemical, and biological tests, as well as intermediate variables used in formulas. Controls measurement data types, replicated array behavior, metrological uncertainty defaults, CRM requirements, norm/SOP method bindings, and validation immutability locks.
/// </summary>
public partial class Test
{
    public string GetFormattedName(int idx = 0)
    {
        if (StructureTypeId == 3)
        {
            var note = TestValues.FirstOrDefault(tv => tv.KeyIdx == idx)?.Note;
            return string.IsNullOrWhiteSpace(note) ? Name : $"{Name} - {note}";
        }
        return Name;
    }

    public string GetFormattedCode(int idx = 0)
    {
        if (StructureTypeId == 3)
        {
            var key = TestValues.FirstOrDefault(tv => tv.KeyIdx == idx)?.Key;
            return string.IsNullOrWhiteSpace(key) ? Code : $"{Code}_{key}";
        }
        return Code;
    }
}

public partial class TestValue
{
    public static string FormatTestName(Test? test, TestValue? tv)
    {
        if (test == null) return string.Empty;
        if (test.StructureTypeId == 3 && !string.IsNullOrWhiteSpace(tv?.Note))
        {
            return $"{test.Name} - {tv.Note}";
        }
        return test.Name;
    }

    public static string FormatTestCode(Test? test, TestValue? tv)
    {
        if (test == null) return string.Empty;
        if (test.StructureTypeId == 3 && !string.IsNullOrWhiteSpace(tv?.Key))
        {
            return $"{test.Code}_{tv.Key}";
        }
        return test.Code;
    }
}
