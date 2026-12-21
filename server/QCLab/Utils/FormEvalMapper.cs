using QCFormula;
using QCLab.Client.Dtos;
using System.Collections;
using System.Globalization;
using System.Text.Json;

namespace QCLab.Utils;

public static class FormEvalMapper
{
    public static List<MeasurementFlatData> MapDictToFlat(Dictionary<string, object?> data, List<FormParamValueDto> formParamValues)
    {
        var result = new List<MeasurementFlatData>();
        foreach (var fpv in formParamValues)
        {
            if (!data.ContainsKey(fpv.Code)) continue;

            var kvp = data[fpv.Code];
            if (kvp == null) continue;

            if (fpv.StructureTypeId == 3)  // Dictionary
            {
                if (kvp is JsonElement jsonEl && jsonEl.ValueKind == JsonValueKind.Object)
                {
                    var prop = jsonEl.EnumerateObject().First(it => it.Name.Equals(fpv.Key));
                    var valDecimal = AsDecimal(prop.Value);
                    if (valDecimal.HasValue)
                    {
                        result.Add(new MeasurementFlatData
                        {
                            TestId = fpv.TestId,
                            Idx = fpv.KeyIdx,
                            Value = valDecimal.Value
                        });
                    }
                }
                else if (kvp is Dictionary<string, object?> dictObj)
                {
                    var valDecimal = AsDecimal(dictObj[fpv.Key]);
                    if (valDecimal.HasValue)
                    {
                        result.Add(new MeasurementFlatData
                        {
                            TestId = fpv.TestId,
                            Idx = fpv.KeyIdx,
                            Value = valDecimal.Value
                        });
                    }
                }
            }
            else if (fpv.StructureTypeId == 2)  // Array
            {
                var list = AsDecimalList(kvp);
                if (list != null)
                {
                    for (int i = 0; i < list.Count; i++)
                    {
                        if (list[i].HasValue)
                        {
                            result.Add(new MeasurementFlatData
                            {
                                TestId = fpv.TestId,
                                Idx = i,
                                Value = list[i].Value
                            });
                        }
                    }
                }
            }
            else // Scalar
            {
                var val = AsDecimal(kvp);
                if (val.HasValue)
                {
                    result.Add(new MeasurementFlatData
                    {
                        TestId = fpv.TestId,
                        Idx = 0,
                        Value = val.Value
                    });
                }
            }
        }

        return result;
    }

    public static Dictionary<string, object?> MapFlatToDict(List<MeasurementFlatData> flatParams, List<FormParamValueDto> formParamsSchema)
    {
        var result = new Dictionary<string, object?>();
        if (formParamsSchema == null) return result;

        var groupedFlat = flatParams.GroupBy(p => p.TestId).ToDictionary(g => g.Key, g => g.ToList());

        foreach (var fpv in formParamsSchema)
        {
            if (fpv.StructureTypeId == 3)  // Dictionary
            {
                if (!result.ContainsKey(fpv.Code))
                {
                    result[fpv.Code] = new Dictionary<string, object?>();
                }
                var dict = (Dictionary<string, object?>)result[fpv.Code]!;
                var flatItem = flatParams.Where(fp => fp.TestId == fpv.TestId && fp.Idx == fpv.KeyIdx).FirstOrDefault();
                dict[fpv.Key] = flatItem?.Value;
            }
            else if (fpv.StructureTypeId == 2)  // Array
            {
                int maxIdx = -1;
                string? relatedGroupKey = fpv.CodeRelatedArrays;

                if (!string.IsNullOrEmpty(relatedGroupKey))
                {
                    var relatedTestIds = formParamsSchema
                        .Where(p => p.CodeRelatedArrays == relatedGroupKey)
                        .Select(p => p.TestId)
                        .Distinct()
                        .ToList();

                    foreach (var relTestId in relatedTestIds)
                    {
                        if (groupedFlat.TryGetValue(relTestId, out var grp))
                        {
                            int m = grp.Any() ? grp.Max(x => x.Idx) : -1;
                            if (m > maxIdx) maxIdx = m;
                        }
                    }
                }
                else
                {
                    if (groupedFlat.TryGetValue(fpv.TestId, out var grp))
                    {
                        maxIdx = grp.Any() ? grp.Max(x => x.Idx) : -1;
                    }
                }

                var list = new List<decimal?>();
                for (int i = 0; i <= maxIdx; i++)
                {
                    list.Add(null);
                }

                if (groupedFlat.TryGetValue(fpv.TestId, out var values))
                {
                    foreach (var v in values)
                    {
                        if (v.Idx >= 0 && v.Idx <= maxIdx)
                        {
                            list[v.Idx] = v.Value;
                        }
                    }
                }

                result[fpv.Code] = list;
            }
            else // Scalar
            {
                var flatItem = flatParams.Where(fp => fp.TestId == fpv.TestId).FirstOrDefault();
                result[fpv.Code] = flatItem?.Value;
            }
        }

        return result;
    }

    /// <summary>
    /// Flattens top-level dictionary entries of type IDictionary into "{outerKey}_{innerKey}",
    /// while leaving numeric values, lists, and other entries as-is.
    /// </summary>
    public static Dictionary<string, object> FlattenNestedDictionaries(
        this IDictionary<string, object> source,
        string separator = "_",
        bool overwriteOnCollision = true)
    {
        ArgumentNullException.ThrowIfNull(source);

        var result = new Dictionary<string, object?>(source.Count);

        foreach (var (key, value) in source)
        {
            if (value is IDictionary nestedDict)
            {
                foreach (DictionaryEntry entry in nestedDict)
                {
                    var innerKey = entry.Key?.ToString() ?? string.Empty;
                    var flattenedKey = $"{key}{separator}{innerKey}";

                    if (overwriteOnCollision || !result.ContainsKey(flattenedKey))
                    {
                        result[flattenedKey] = entry.Value;
                    }
                }
            }
            else
            {
                if (overwriteOnCollision || !result.ContainsKey(key))
                {
                    result[key] = value;
                }
            }
        }

        return result;
    }

    public static Dictionary<string, object?> RestoreFromFlatDict(
        IDictionary<string, object?> originalDict,
        IDictionary<string, object?> flatDict)
    {
        if (originalDict == null) throw new ArgumentNullException(nameof(originalDict));
        if (flatDict == null) throw new ArgumentNullException(nameof(flatDict));

        var restored = new Dictionary<string, object?>(originalDict.Count, StringComparer.Ordinal);

        foreach (var (key, value) in originalDict)
        {
            if (value is IDictionary nestedDict)
            {
                var restoredNested = new Dictionary<string, object?>(nestedDict.Count, StringComparer.Ordinal);

                foreach (DictionaryEntry entry in nestedDict)
                {
                    string childKey = entry.Key?.ToString() ?? string.Empty;
                    string flatKey = $"{key}_{childKey}";

                    object? rawSource = flatDict.TryGetValue(flatKey, out object? updatedEntry)
                        ? updatedEntry
                        : entry.Value;

                    restoredNested[childKey] = NormalizeFlatValue(rawSource);
                }

                restored[key] = restoredNested;
            }
            else
            {
                // Non-dictionary items (scalars, lists, or null): use flatDict[key] if updated, else copy from originalDict
                object? rawSource = flatDict.TryGetValue(key, out object? updatedTopLevel)
                    ? updatedTopLevel
                    : value;

                restored[key] = NormalizeFlatValue(rawSource);
            }
        }

        return restored;
    }

    private static object? NormalizeFlatValue(object? rawValue)
    {
        if (rawValue == null)
        {
            return null;
        }

        if (rawValue is IEnumerable enumerable and not string)
        {
            var list = new List<decimal?>();
            foreach (var item in enumerable)
            {
                list.Add(item is null
                    ? null
                    : Convert.ToDecimal(item, CultureInfo.InvariantCulture));
            }

            return list;
        }

        if (rawValue is decimal or int or long or short or byte or double or float)
        {
            return Convert.ToDecimal(rawValue, CultureInfo.InvariantCulture);
        }

        return rawValue;
    }

    private static decimal? AsDecimal(object? val)
    {
        if (val == null) return null;
        if (val is JsonElement el)
        {
            if (el.ValueKind == JsonValueKind.Number && el.TryGetDecimal(out var d)) return d;
            if (el.ValueKind == JsonValueKind.String && decimal.TryParse(el.GetString(), out var sd)) return sd;
            return null;
        }
        try
        {
            return Convert.ToDecimal(val);
        }
        catch
        {
            return null;
        }
    }

    private static List<decimal?>? AsDecimalList(object? val)
    {
        if (val == null) return null;
        if (val is JsonElement el && el.ValueKind == JsonValueKind.Array)
        {
            var list = new List<decimal?>();
            foreach (var item in el.EnumerateArray())
            {
                list.Add(AsDecimal(item));
            }
            return list;
        }
        if (val is System.Collections.IEnumerable enumerable && !(val is string))
        {
            var list = new List<decimal?>();
            foreach (var item in enumerable)
            {
                list.Add(AsDecimal(item));
            }
            return list;
        }
        return null;
    }

    public static object? ConvertToConditionPassValue(object? condVal)
    {
        if (condVal == null) return null;
        if (condVal is IDictionary dict)
        {
            var resDict = new Dictionary<string, bool?>();
            foreach (DictionaryEntry entry in dict)
            {
                var keyStr = entry.Key?.ToString() ?? "";
                resDict[keyStr] = ConvertToBoolScalar(entry.Value);
            }
            return resDict;
        }
        if (condVal is IEnumerable list && !(condVal is string))
        {
            var passList = new List<bool?>();
            foreach (var item in list)
            {
                passList.Add(ConvertToBoolScalar(item));
            }
            return passList;
        }
        return ConvertToBoolScalar(condVal);
    }

    private static bool? ConvertToBoolScalar(object? item)
    {
        if (item == null) return null;
        if (item is bool b) return b;
        if (decimal.TryParse(item.ToString(), out decimal dec)) return dec != 0;
        return null;
    }
}
