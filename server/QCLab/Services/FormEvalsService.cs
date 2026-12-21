using Microsoft.EntityFrameworkCore;
using QCFormula;
using QCLab.Client.Dtos;
using QCLab.Client.Services.Interfaces;
using QCLab.Models;
using QCLab.Utils;

namespace QCLab.Services;

public class FormEvalsService : IFormEvalsService
{
    private readonly QualityControlContext _context;

    public FormEvalsService(QualityControlContext context)
    {
        _context = context;
    }

    public async Task<List<FormEvalDto>> GetFormEvals(long formId)
    {
        var evals = await _context.FormEvals
            .Include(e => e.FormEvalParams)
            .Where(e => e.FormId == formId)
            .ToListAsync();

        var formParamValues = await FormsService.GetFormParamValuesStatic(_context, formId);

        return evals.Select(e => MapToDto(e, formParamValues)).ToList();
    }

    public async Task<List<FormEvalImportOptionDto>> GetFormEvalImportOptions(long formId)
    {
        return await _context.FormEvals
            .Where(e => e.FormId == formId)
            .OrderBy(e => e.Id)
            .Select(e => new FormEvalImportOptionDto
            {
                Id = e.Id,
                Label = !string.IsNullOrEmpty(e.Description) ? e.Description : $"Test Case {e.Id}"
            })
            .ToListAsync();
    }

    public async Task<FormEvalDto?> GetFormEval(long id)
    {
        var eval = await _context.FormEvals
            .Include(e => e.FormEvalParams)
            .FirstOrDefaultAsync(e => e.Id == id);

        if (eval == null) return null;

        var formParams = await FormsService.GetFormParamValuesStatic(_context, eval.FormId);

        return MapToDto(eval, formParams);
    }

    public async Task<IdDto> CreateFormEval(CreateFormEvalDto dto)
    {
        var eval = new FormEval
        {
            FormId = dto.FormId,
            Description = dto.Description
        };

        _context.FormEvals.Add(eval);
        await _context.SaveChangesAsync();

        return new IdDto { Id = eval.Id };
    }

    public async Task UpdateFormEval(long id, UpdateFormEvalDto dto)
    {
        using var transaction = await _context.Database.BeginTransactionAsync();
        try
        {
            var eval = await _context.FormEvals
                .Include(e => e.FormEvalParams)
                .FirstOrDefaultAsync(e => e.Id == id);

            if (eval == null) throw new ArgumentException("Form eval not found");

            eval.Description = dto.Description;

            // Remove existing params and save changes immediately to prevent EF Core tracking conflicts
            _context.FormEvalParams.RemoveRange(eval.FormEvalParams);
            await _context.SaveChangesAsync();

            var formParams = await FormsService.GetFormParamValuesStatic(_context, eval.FormId);

            // 1. Process Measurement Data (Inputs)
            if (dto.MeasurementData != null)
            {
                var flatInputs = FormEvalMapper.MapDictToFlat(dto.MeasurementData, formParams.Where(p => !p.IsCalculated).ToList());
                foreach (var item in flatInputs)
                {
                    _context.FormEvalParams.Add(new FormEvalParam
                    {
                        EvalId = id,
                        FormId = eval.FormId,
                        TestId = item.TestId,
                        Idx = item.Idx,
                        Value = item.Value,
                        ExpectedValue = null, 
                        IsMatch = false
                    });
                }
            }

            // 2. Process Expected Results
            if (dto.ExpectedResults != null)
            {
                var flatExpected = FormEvalMapper.MapDictToFlat(dto.ExpectedResults, formParams.Where(p => p.IsCalculated).ToList());
                foreach (var item in flatExpected)
                {
                    _context.FormEvalParams.Add(new FormEvalParam
                    {
                        EvalId = id,
                        FormId = eval.FormId,
                        TestId = item.TestId,
                        Idx = item.Idx,
                        Value = null, // Actual value will be calculated later
                        ExpectedValue = item.Value,
                        IsMatch = false
                    });
                }
            }

            await _context.SaveChangesAsync();
            await transaction.CommitAsync();
        }
        catch (Exception)
        {
            await transaction.RollbackAsync();
            throw;
        }

        await CalculateFormEval(id);
    }

    public async Task DeleteFormEval(long id)
    {
        using var transaction = await _context.Database.BeginTransactionAsync();
        try
        {
            var params_ = await _context.FormEvalParams.Where(p => p.EvalId == id).ToListAsync();
            _context.FormEvalParams.RemoveRange(params_);

            var eval = await _context.FormEvals.FindAsync(id);
            if (eval != null)
            {
                _context.FormEvals.Remove(eval);
            }

            await _context.SaveChangesAsync();
            await transaction.CommitAsync();
        }
        catch (Exception)
        {
            await transaction.RollbackAsync();
            throw;
        }
    }

    public async Task<FormEvalDto> CalculateFormEval(long id)
    {
        var eval = await _context.FormEvals
            .Include(e => e.FormEvalParams)
            .Include(e => e.Form)
            .FirstOrDefaultAsync(e => e.Id == id);

        if (eval == null) throw new ArgumentException("Form eval not found");

        var formId = eval.FormId;
        var formParams = await FormsService.GetFormParamValuesStatic(_context, formId);

        // 1. Prepare measurementData (Inputs) using FormEvalMapper.MapFlatToDict
        var inputParamIds = formParams.Where(fp => !fp.IsCalculated).Select(fp => fp.TestId).ToHashSet();
        var flatInputs = eval.FormEvalParams
            .Where(p => inputParamIds.Contains(p.TestId) && p.Value.HasValue)
            .Select(p => new MeasurementFlatData { TestId = p.TestId, Idx = p.Idx, Value = p.Value!.Value })
            .ToList();

        var measurementData = FormEvalMapper.MapFlatToDict(flatInputs, formParams.Where(p => !p.IsCalculated).ToList());

        // Call EvaluateFormCalculations from FormsService
        Dictionary<string, object> results;
        try
        {
            var formsServiceInstance = new FormsService(_context, this, null!);
            results = await formsServiceInstance.EvaluateFormCalculations(formId, measurementData!);
        }
        catch (Exception ex)
        {
            throw new Exception($"Evaluation error: {ex.Message}", ex);
        }

        // 5. Update database with results
        var calcParams = formParams.Where(p => p.IsCalculated).ToList();
        var calcDictKeys = formParams
            .Where(p => p.IsCalculated && p.StructureTypeId != 2)
            .Select(p => (p.TestId, p.KeyIdx))
            .ToHashSet();
        var calcArrayTestIds = formParams
            .Where(p => p.IsCalculated && p.StructureTypeId == 2)
            .Select(p => p.TestId)
            .ToHashSet();

        bool IsCalculatedParam(long testId, int idx) =>
            calcArrayTestIds.Contains(testId) || calcDictKeys.Contains((testId, idx));

        // 5a. Capture existing ExpectedValues before clearing
        var existingExpected = eval.FormEvalParams
            .Where(p => IsCalculatedParam(p.TestId, p.Idx) && p.ExpectedValue.HasValue)
            .ToDictionary(p => (p.TestId, p.Idx), p => p.ExpectedValue!.Value);

        // 5b. Get calculated results in flat format (non-nulls)
        var flatResults = FormEvalMapper.MapDictToFlat(results!, calcParams)
            .ToDictionary(p => (p.TestId, p.Idx), p => p.Value);

        // 5c. Identify all keys that should have a row
        var keysToCreate = new HashSet<(long testId, int idx)>();
        foreach (var k in existingExpected.Keys) keysToCreate.Add(k);
        foreach (var k in flatResults.Keys) keysToCreate.Add(k);

        // 5d. Remove existing calculated rows and save changes immediately
        var existingCalcRows = eval.FormEvalParams
            .Where(p => IsCalculatedParam(p.TestId, p.Idx))
            .ToList();
        
        _context.FormEvalParams.RemoveRange(existingCalcRows);
        foreach (var row in existingCalcRows)
        {
            eval.FormEvalParams.Remove(row);
        }
        await _context.SaveChangesAsync();

        foreach (var key in keysToCreate)
        {
            decimal? calculatedVal = flatResults.TryGetValue(key, out decimal cv) ? cv : (decimal?)null;
            decimal? expectedVal = existingExpected.TryGetValue(key, out decimal ev) ? ev : (decimal?)null;

            if (!calculatedVal.HasValue && !expectedVal.HasValue) continue;
            
            var newParam = new FormEvalParam
            {
                EvalId = id,
                FormId = formId,
                TestId = key.testId,
                Idx = key.idx,
                Value = calculatedVal,
                ExpectedValue = expectedVal,
                IsMatch = false
            };
            UpdateIsMatch(newParam, formParams);
            _context.FormEvalParams.Add(newParam);
        }

        await _context.SaveChangesAsync();
        eval.FormEvalParams = await _context.FormEvalParams.Where(p => p.EvalId == id).ToListAsync();
        return MapToDto(eval, formParams);
    }

    private void UpdateIsMatch(FormEvalParam p, List<FormParamValueDto> formParams)
    {
        if (p.ExpectedValue.HasValue && p.Value.HasValue)
        {
            p.IsMatch = p.Value.Value == p.ExpectedValue.Value;
        }
        else
        {
            p.IsMatch = false;
        }
    }

    private FormEvalDto MapToDto(FormEval e, List<FormParamValueDto> formParamValues)
    {
        var dto = new FormEvalDto
        {
            Id = e.Id,
            FormId = e.FormId,
            Description = e.Description,
            MeasurementData = new Dictionary<string, object?>(),
            CalculatedResults = new Dictionary<string, object?>(),
            ExpectedResults = new Dictionary<string, EvalResultDto>()
        };

        var groupedEvalParams = e.FormEvalParams.GroupBy(p => p.TestId).ToDictionary(g => g.Key, g => g.ToList());

        var flatAll = e.FormEvalParams
            .Where(p => p.Value.HasValue)
            .Select(p => new MeasurementFlatData { TestId = p.TestId, Idx = p.Idx, Value = p.Value!.Value })
            .ToList();

        var inputParamValues = formParamValues.Where(p => !p.IsCalculated).ToList();
        var calcParamValues = formParamValues.Where(p => p.IsCalculated).ToList();

        dto.MeasurementData = FormEvalMapper.MapFlatToDict(flatAll, inputParamValues);
        dto.CalculatedResults = FormEvalMapper.MapFlatToDict(flatAll, calcParamValues);

        var calcParamTestIds = calcParamValues.Select(p => p.TestId).ToHashSet();
        var flatCalculatedExpected = e.FormEvalParams
            .Where(p => calcParamTestIds.Contains(p.TestId) && p.ExpectedValue.HasValue)
            .Select(p => new MeasurementFlatData { TestId = p.TestId, Idx = p.Idx, Value = p.ExpectedValue!.Value })
            .ToList();
        var reconstructedExpected = FormEvalMapper.MapFlatToDict(flatCalculatedExpected, calcParamValues);
        
        foreach (var paramInfo in calcParamValues.GroupBy(p => p.TestId).Select(g => g.First()))
        {
            string code = paramInfo.Code;
            object? expected = reconstructedExpected.TryGetValue(code, out var ex) ? ex : null;
            
            var testEntity = _context.Tests.Include(t => t.TestValues).First(t => t.Id == paramInfo.TestId);
            long structureTypeId = testEntity.StructureTypeId;

            object isMatchObj;
            if (structureTypeId == 2)
            {
                var valList = dto.CalculatedResults.TryGetValue(code, out var vr) ? vr as List<decimal?> : null;
                var expList = expected as List<decimal?>;
                
                long maxCount = 0;
                if (valList != null) maxCount = Math.Max(maxCount, valList.Count);
                if (expList != null) maxCount = Math.Max(maxCount, expList.Count);

                if (maxCount > 0)
                {
                    var matchList = new List<bool>(new bool[maxCount]);
                    if (groupedEvalParams.TryGetValue(paramInfo.TestId, out var group))
                    {
                        foreach (var item in group) if (item.Idx < matchList.Count) matchList[item.Idx] = item.IsMatch;
                    }
                    isMatchObj = matchList;
                }
                else
                {
                    isMatchObj = false;
                }
            }
            else if (structureTypeId == 3)
            {
                var matchDict = new Dictionary<string, bool>();
                var formParamsForTest = calcParamValues.Where(p => p.TestId == paramInfo.TestId).ToList();

                foreach (var fp in formParamsForTest)
                {
                    var tv = testEntity?.TestValues.FirstOrDefault(v => v.KeyIdx == fp.KeyIdx);
                    string dictKey = tv?.Key ?? fp.KeyIdx.ToString();
                    int keyIdx = fp.KeyIdx;

                    bool matched = false;
                    if (groupedEvalParams.TryGetValue(paramInfo.TestId, out var group))
                    {
                        var evalParam = group.FirstOrDefault(g => g.Idx == keyIdx);
                        if (evalParam != null)
                        {
                            matched = evalParam.IsMatch;
                        }
                    }
                    matchDict[dictKey] = matched;
                }

                isMatchObj = matchDict;
            }
            else
            {
                isMatchObj = groupedEvalParams.TryGetValue(paramInfo.TestId, out var group) ? group.First().IsMatch : false;
            }

            dto.ExpectedResults[code] = new EvalResultDto { Value = expected, IsMatch = isMatchObj };
        }

        return dto;
    }
}
