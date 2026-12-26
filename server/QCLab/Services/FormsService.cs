using Microsoft.EntityFrameworkCore;
using QCLab.Client.Dtos;
using QCLab.Client.Services.Interfaces;
using QCLab.Models;
using QCFormula;
using QCLab.Utils;

namespace QCLab.Services;

public class FormsService : IFormsService
{
    private readonly QualityControlContext _context;
    private readonly ElectronicSignatureService _signatureService;
    private readonly IFormEvalsService _evalsService;

    public FormsService(QualityControlContext context, IFormEvalsService evalsService, ElectronicSignatureService signatureService)
    {
        _context = context;
        _evalsService = evalsService;
        _signatureService = signatureService;
    }

    // GET /forms
    public async Task<List<FormDto>> GetAllForms()
    {
        var forms = await _context.Forms
            .Include(f => f.FormGroup)
            .Include(f => f.FormParamValues)
            .Select(f => new FormDto
            {
                Id = f.Id,
                Name = $"{f.FormGroup.Name} ({f.Version})",
                CustomNav = f.CustomNav,
                IsCustomized = f.IsCustomized,
                IsCancelled = f.IsCancelled,
                IsSubmitted = f.IsSubmitted,
                IsValidated = f.IsValidated,
                FormParams = f.FormParamValues.OrderBy(fp => fp.NrOrd).Select(fp => new FormParamSimpleDto
                {
                    TestId = fp.TestId,
                    IsCalculated = fp.IsCalculated,
                    CodeRelatedArrays = fp.CodeRelatedArrays,
                    IsRequired = fp.IsRequired,
                    DefaultValue = fp.DefaultValue,
                    NrOrd = fp.NrOrd,
                    ConditionNote = fp.ConditionNote,
                    IsPublic = fp.IsPublic
                }).ToList()
            })
            .ToListAsync();

        return forms;
    }

    // GET /forms/{id}
    public async Task<FormDetailDto?> GetForm(long id)
    {
        var form = await _context.Forms
            .Include(f => f.FormGroup)
            .Include(f => f.UserSubmitted)
            .Include(f => f.UserValidated)
            .Include(f => f.UserCancelled)
            .FirstOrDefaultAsync(f => f.Id == id);

        if (form == null) return null;

        return new FormDetailDto
        {
            Id = form.Id,
            FormGroupId = form.FormGroupId,
            Version = form.Version,
            DaysActiveForEditing = form.DaysActiveForEditing,
            CustomNav = form.CustomNav,
            IsCustomized = form.IsCustomized,
            IsSubmitted = form.IsSubmitted,
            UserSubmittedId = form.UserSubmittedId,
            UserSubmittedTag = form.UserSubmitted?.Tag,
            DateSubmitted = form.DateSubmitted,
            CommentsSubmitted = form.CommentsSubmitted,
            IsValidated = form.IsValidated,
            UserValidatedTag = form.UserValidated?.Tag,
            DateValidated = form.DateValidated,
            CommentsValidated = form.CommentsValidated,
            IsCancelled = form.IsCancelled,
            UserCancelledTag = form.UserCancelled?.Tag,
            DateCancelled = form.DateCancelled,
            CommentsCancelled = form.CommentsCancelled,
            Name = $"{form.FormGroup.Name} ({form.Version})"
        };
    }

    // POST /forms
    public async Task<IdDto> CreateForm(CreateFormDto dto, long userId)
    {
        var form = new Form
        {
            FormGroupId = dto.FormGroupId,
            Version = dto.Version,
            DaysActiveForEditing = dto.DaysActiveForEditing,
            CustomNav = dto.CustomNav,
            IsCustomized = dto.IsCustomized,
            UserSubmittedId = userId,
            DateSubmitted = dto.SubmittedDate ?? DateTime.UtcNow
        };

        _context.Forms.Add(form);
        await SaveChangesWithDetailedException();

        return new() { Id = form.Id };
    }

    // PUT /forms/{id}
    public async Task UpdateForm(long id, UpdateFormDto dto, long userId)
    {
        var form = await _context.Forms.FindAsync(id);
        if (form == null) throw new ArgumentException("Form not found");
        if (form.IsValidated) throw new InvalidOperationException("Cannot update a validated form.");

        // Ensure IDs are valid to avoid FK failures
        if (dto.FormGroupId > 0)
        {
            form.FormGroupId = dto.FormGroupId;
        }
        
        form.Version = dto.Version;
        form.DaysActiveForEditing = dto.DaysActiveForEditing;
        form.CustomNav = dto.CustomNav;
        form.IsCustomized = dto.IsCustomized;
        
        if (!form.IsSubmitted && userId > 0)
        {
            form.UserSubmittedId = userId;
            form.DateSubmitted = DateTime.UtcNow;
        }

        await SaveChangesWithDetailedException();
    }

    // GET /forms/{id}/params
    public async Task<List<FormParamValueDto>> GetFormParamValues(long id)
    {
        return await GetFormParamValuesStatic(_context, id);
    }

    public static async Task<List<FormParamValueDto>> GetFormParamValuesStatic(QualityControlContext context, long id)
    {
        var formParamValues = await context.FormParamValues
            .Include(fp => fp.TestValue)
                .ThenInclude(tv => tv.Test)
            .Include(fp => fp.FormConditionEvals)
            .Where(fp => fp.FormId == id)
            .OrderBy(fp => fp.NrOrd)
            .ToListAsync();

        var paramsList = new List<FormParamValueDto>();

        foreach (var p in formParamValues)
        {
            var dto = new FormParamValueDto
            {
                FormId = p.FormId,
                TestId = p.TestId,
                KeyIdx = p.KeyIdx,
                IsCalculated = p.IsCalculated,
                Formula = p.Formula,
                CodeRelatedArrays = p.CodeRelatedArrays,
                IsRequired = p.IsRequired,
                IsPublic = p.IsPublic,
                DefaultValue = p.DefaultValue,
                NrOrd = p.NrOrd,
                NrOrdCalc = p.NrOrdCalc,
                Code = p.TestValue.Test.Code,
                Name = p.Test.Name,
                Key = p.TestValue.Key,
                TypeId = p.TestValue.TypeId,
                StructureTypeId = p.TestValue.Test.StructureTypeId,
                HasCondition = p.HasCondition,
                Condition = p.Condition,
                ConditionNote = p.ConditionNote,
                Evals = p.FormConditionEvals.Select(e => new FormConditionEvalDto
                {
                    Id = e.Id,
                    FormId = e.FormId,
                    TestId = e.TestId,
                    KeyIdx = e.KeyIdx,
                    Value = e.Value,
                    Result = e.Result,
                    ExpectedResult = e.ExpectedResult,
                    IsMatch = e.IsMatch,
                    Note = e.Note
                }).ToList()
            };

            if (p.IsCalculated && !string.IsNullOrEmpty(p.Formula))
            {
                try
                {
                    var dependencies = QCFormula.Formula.ExtractParameters(p.Formula);
                    dependencies.Sort();
                    var formattedDeps = dependencies.Select(dep => dep.EndsWith("__") ? $"[[{dep.Substring(0, dep.Length - 2)}]]" : $"[{dep}]");
                    dto.Dependencies = string.Join(", ", formattedDeps);
                }
                catch (Exception e)
                {
                    Console.Error.WriteLine($"Could not extract parameters for formula '{p.Formula}': {e}");
                }
            }
            paramsList.Add(dto);
        }

        return paramsList;
    }

    // PUT /forms/{id}/params/reorder
    public async Task ReorderFormParamValues(long id, List<ReorderFormParamValueDto> reorderedParams)
    {
        using var transaction = await _context.Database.BeginTransactionAsync();
        try
        {
            foreach (var param in reorderedParams)
            {
                var formParam = await _context.FormParamValues.FindAsync(id, param.TestId, param.KeyIdx);
                if (formParam != null)
                {
                    formParam.NrOrd = param.NrOrd;
                }
            }
            await SaveChangesWithDetailedException();
            await UpdateCalculationOrder(id);
            await transaction.CommitAsync();
        }
        catch (Exception)
        {
            await transaction.RollbackAsync();
            throw;
        }
    }

    // PUT /forms/{id}/params/batch-update
    public async Task BatchUpdateFormParamValues(long id, List<BatchUpdateFormParamValueDto> paramsData)
    {
        var form = await _context.Forms.FindAsync(id);
        if (form == null) throw new ArgumentException("Form not found");
        if (form.IsValidated) throw new InvalidOperationException("Cannot modify a validated form.");

        using var transaction = await _context.Database.BeginTransactionAsync();
        try
        {
            var existingParams = await _context.FormParamValues
                .Where(fp => fp.FormId == id)
                .Select(fp => new { fp.TestId, fp.KeyIdx })
                .ToListAsync();
            var receivedKeys = paramsData
                .Where(p => p.TestId != 0)
                .Select(p => (p.TestId, p.KeyIdx))
                .ToHashSet();

            var paramsToDelete = existingParams
                .Where(ep => !receivedKeys.Contains((ep.TestId, ep.KeyIdx)))
                .ToList();
            if (paramsToDelete.Count > 0)
            {
                var deleteKeys = paramsToDelete.Select(ep => (ep.TestId, ep.KeyIdx)).ToHashSet();
                var toDelete = (await _context.FormParamValues
                    .Where(fp => fp.FormId == id)
                    .ToListAsync())
                    .Where(fp => deleteKeys.Contains((fp.TestId, fp.KeyIdx)))
                    .ToList();
                _context.FormParamValues.RemoveRange(toDelete);

                var evalsToDelete = (await _context.FormConditionEvals
                    .Where(e => e.FormId == id)
                    .ToListAsync())
                    .Where(e => deleteKeys.Contains((e.TestId, e.KeyIdx)))
                    .ToList();
                _context.FormConditionEvals.RemoveRange(evalsToDelete);
            }

            foreach (var param in paramsData)
            {
                if (param.TestId == 0) continue;

                var test = await _context.Tests.FindAsync(param.TestId);
                var isPublic = test != null && !test.IsParam && param.IsPublic;

                var existing = await _context.FormParamValues
                    .Include(fp => fp.FormConditionEvals)
                    .FirstOrDefaultAsync(fp => fp.FormId == id && fp.TestId == param.TestId && fp.KeyIdx == param.KeyIdx);

                if (existing != null)
                {
                    existing.IsCalculated = param.IsCalculated;
                    existing.Formula = param.Formula;
                    existing.CodeRelatedArrays = param.CodeRelatedArrays;
                    existing.IsRequired = param.IsRequired;
                    existing.IsPublic = isPublic;
                    existing.DefaultValue = param.DefaultValue;
                    existing.NrOrd = param.NrOrd;
                    existing.NrOrdCalc = 0;
                    SetFormulaDependencies(existing);

                    existing.HasCondition = param.HasCondition;
                    if (param.HasCondition)
                    {
                        if (string.IsNullOrWhiteSpace(param.Condition))
                        {
                            throw new ArgumentException("Condition is required when Has Condition is enabled.");
                        }
                        ValidateSpecTestCondition(param.Condition);

                        existing.Condition = param.Condition;
                        existing.ConditionNote = param.ConditionNote;

                        _context.FormConditionEvals.RemoveRange(existing.FormConditionEvals);
                        existing.FormConditionEvals = param.Evals.Select(e => new FormConditionEval
                        {
                            FormId = id,
                            TestId = param.TestId,
                            KeyIdx = param.KeyIdx,
                            Value = e.Value,
                            ExpectedResult = e.ExpectedResult,
                            Note = e.Note
                        }).ToList();

                        RecalculateFormConditionEvaluations(existing.Condition, existing.FormConditionEvals.ToList());
                    }
                    else
                    {
                        existing.Condition = null;
                        existing.ConditionNote = null;
                        _context.FormConditionEvals.RemoveRange(existing.FormConditionEvals);
                        existing.FormConditionEvals.Clear();
                    }
                }
                else
                {
                    var newParam = new FormParamValue
                    {
                        FormId = id,
                        TestId = param.TestId,
                        KeyIdx = param.KeyIdx,
                        IsCalculated = param.IsCalculated,
                        Formula = param.Formula,
                        CodeRelatedArrays = param.CodeRelatedArrays,
                        IsRequired = param.IsRequired,
                        IsPublic = isPublic,
                        DefaultValue = param.DefaultValue,
                        NrOrd = param.NrOrd,
                        NrOrdCalc = 0,
                        HasCondition = param.HasCondition,
                        Condition = param.HasCondition ? param.Condition : null,
                        ConditionNote = param.HasCondition ? param.ConditionNote : null
                    };
                    SetFormulaDependencies(newParam);

                    if (param.HasCondition)
                    {
                        if (string.IsNullOrWhiteSpace(param.Condition))
                        {
                            throw new ArgumentException("Condition is required when Has Condition is enabled.");
                        }
                        ValidateSpecTestCondition(param.Condition);

                        newParam.FormConditionEvals = param.Evals.Select(e => new FormConditionEval
                        {
                            FormId = id,
                            TestId = param.TestId,
                            KeyIdx = param.KeyIdx,
                            Value = e.Value,
                            ExpectedResult = e.ExpectedResult,
                            Note = e.Note
                        }).ToList();

                        RecalculateFormConditionEvaluations(newParam.Condition, newParam.FormConditionEvals.ToList());
                    }

                    _context.FormParamValues.Add(newParam);
                }
            }

            await SaveChangesWithDetailedException();
            await UpdateCalculationOrder(id);

            // After batch update, if the form is submitted, we must ensure it's still structurally valid
            if (form.IsSubmitted)
            {
                await InternalValidateFormStructure(id);
                await RecalculateAllEvals(id);
            }

            await transaction.CommitAsync();
        }
        catch (Exception)
        {
            await transaction.RollbackAsync();
            throw;
        }
    }

    // POST /forms/{id}/params
    public async Task<IdDto> AddFormParamValue(long id, CreateFormParamValueDto dto)
    {
        var form = await _context.Forms.FindAsync(id);
        if (form == null) throw new ArgumentException("Form not found");
        if (form.IsValidated) throw new InvalidOperationException("Cannot modify a validated form.");

        var parentParam = await _context.FormParams.FindAsync(id, dto.TestId);
        if (parentParam == null)
        {
            parentParam = new FormParam { FormId = id, TestId = dto.TestId };
            _context.FormParams.Add(parentParam);
        }

        var test = await _context.Tests.FindAsync(dto.TestId);
        if (test == null) throw new ArgumentException("Test not found");

        var formParam = new FormParamValue
        {
            FormId = id,
            TestId = dto.TestId,
            KeyIdx = dto.KeyIdx,
            IsCalculated = dto.IsCalculated,
            Formula = dto.Formula,
            CodeRelatedArrays = dto.CodeRelatedArrays,
            IsRequired = dto.IsRequired,
            IsPublic = !test.IsParam && dto.IsPublic,
            DefaultValue = dto.DefaultValue,
            NrOrd = dto.NrOrd,
            NrOrdCalc = dto.NrOrdCalc,
            HasCondition = dto.HasCondition,
            Condition = dto.HasCondition ? dto.Condition : null,
            ConditionNote = dto.HasCondition ? dto.ConditionNote : null
        };
        SetFormulaDependencies(formParam);

        if (dto.HasCondition)
        {
            if (string.IsNullOrWhiteSpace(dto.Condition))
            {
                throw new ArgumentException("Condition is required when Has Condition is enabled.");
            }
            ValidateSpecTestCondition(dto.Condition);

            formParam.FormConditionEvals = dto.Evals.Select(e => new FormConditionEval
            {
                FormId = id,
                TestId = dto.TestId,
                KeyIdx = dto.KeyIdx,
                Value = e.Value,
                ExpectedResult = e.ExpectedResult,
                Note = e.Note
            }).ToList();

            RecalculateFormConditionEvaluations(formParam.Condition, formParam.FormConditionEvals.ToList());
        }

        _context.FormParamValues.Add(formParam);
        await SaveChangesWithDetailedException();
        await UpdateCalculationOrder(id);

        if (form.IsSubmitted)
        {
            try 
            { 
                await InternalValidateFormStructure(id, (dto.TestId, dto.KeyIdx)); 
                await RecalculateAllEvals(id);
            }
            catch 
            { 
                _context.FormParamValues.Remove(formParam); 
                var evals = await _context.FormConditionEvals.Where(e => e.FormId == id && e.TestId == dto.TestId && e.KeyIdx == dto.KeyIdx).ToListAsync();
                _context.FormConditionEvals.RemoveRange(evals);
                await _context.SaveChangesAsync(); 
                throw; 
            }
        }

        return new() { Id = formParam.TestId };
    }

    // PUT /forms/{id}/params/{testId}
    public async Task UpdateFormParamValue(long id, long testId, UpdateFormParamValueDto dto) => await UpdateFormParamValue(id, testId, 0, dto);

    // PUT /forms/{id}/params/{testId}/{keyIdx}
    public async Task UpdateFormParamValue(long id, long testId, int keyIdx, UpdateFormParamValueDto dto)
    {
        var form = await _context.Forms.FindAsync(id);
        if (form == null) throw new ArgumentException("Form not found");
        if (form.IsValidated) throw new InvalidOperationException("Cannot modify a validated form.");

        var formParam = await _context.FormParamValues
            .Include(fp => fp.Test)
            .Include(fp => fp.FormConditionEvals)
            .FirstOrDefaultAsync(fp => fp.FormId == id && fp.TestId == testId && fp.KeyIdx == keyIdx);
        if (formParam == null) throw new ArgumentException("Form parameter not found");

        var oldIsCalculated = formParam.IsCalculated;
        var oldIsPublic = formParam.IsPublic;
        var oldFormula = formParam.Formula;
        var oldHasCondition = formParam.HasCondition;
        var oldCondition = formParam.Condition;
        var oldConditionNote = formParam.ConditionNote;

        formParam.IsCalculated = dto.IsCalculated;
        formParam.IsPublic = !formParam.Test.IsParam && dto.IsPublic;
        formParam.Formula = dto.Formula;
        formParam.CodeRelatedArrays = dto.CodeRelatedArrays;
        formParam.IsRequired = dto.IsRequired;
        formParam.DefaultValue = dto.DefaultValue;
        formParam.NrOrd = dto.NrOrd;
        formParam.NrOrdCalc = dto.NrOrdCalc;

        formParam.HasCondition = dto.HasCondition;
        if (dto.HasCondition)
        {
            if (string.IsNullOrWhiteSpace(dto.Condition))
            {
                throw new ArgumentException("Condition is required when Has Condition is enabled.");
            }
            ValidateSpecTestCondition(dto.Condition);

            formParam.Condition = dto.Condition;
            formParam.ConditionNote = dto.ConditionNote;

            _context.FormConditionEvals.RemoveRange(formParam.FormConditionEvals);
            formParam.FormConditionEvals = dto.Evals.Select(e => new FormConditionEval
            {
                FormId = id,
                TestId = testId,
                KeyIdx = keyIdx,
                Value = e.Value,
                ExpectedResult = e.ExpectedResult,
                Note = e.Note
            }).ToList();

            RecalculateFormConditionEvaluations(formParam.Condition, formParam.FormConditionEvals.ToList());
        }
        else
        {
            formParam.Condition = null;
            formParam.ConditionNote = null;
            _context.FormConditionEvals.RemoveRange(formParam.FormConditionEvals);
            formParam.FormConditionEvals.Clear();
        }

        SetFormulaDependencies(formParam);

        await SaveChangesWithDetailedException();
        await UpdateCalculationOrder(id);

        if (form.IsSubmitted)
        {
            try 
            { 
                await InternalValidateFormStructure(id, (testId, keyIdx)); 
                await RecalculateAllEvals(id);
            }
            catch 
            { 
                formParam.IsCalculated = oldIsCalculated; 
                formParam.IsPublic = oldIsPublic;
                formParam.Formula = oldFormula; 
                formParam.HasCondition = oldHasCondition;
                formParam.Condition = oldCondition;
                formParam.ConditionNote = oldConditionNote;
                await _context.SaveChangesAsync(); 
                throw; 
            }
        }
    }

    private void SetFormulaDependencies(FormParamValue param)
    {
        if (param.IsCalculated && !string.IsNullOrWhiteSpace(param.Formula))
        {
            try
            {
                var dependencies = QCFormula.Formula.ExtractParameters(param.Formula);
                var cleanDeps = dependencies.Select(d => d.EndsWith("__") ? d.Substring(0, d.Length - 2) : d);
                param.FormulaDependencies = string.Join(",", cleanDeps);
            }
            catch
            {
                param.FormulaDependencies = "";
            }
        }
        else
        {
            param.FormulaDependencies = "";
        }
    }

    private async Task RecalculateAllEvals(long formId)
    {
        var evals = await _context.FormEvals.Where(e => e.FormId == formId).ToListAsync();
        foreach (var ev in evals)
        {
            await _evalsService.CalculateFormEval(ev.Id);
        }
    }

    private async Task UpdateCalculationOrder(long formId)
    {
        var formParamValues = await _context.FormParamValues
            .Include(fp => fp.Test)
            .Include(fp => fp.TestValue)
            .Where(fp => fp.FormId == formId)
            .OrderBy(fp => fp.NrOrd)
            .ToListAsync();

        string GetParameterKeyName(FormParamValue fp)
        {
            var code = TestValue.FormatTestCode(fp.Test, fp.TestValue);
            return code + (fp.Test.StructureTypeId == 2 ? "__" : "");
        }

        var orderedCodes = formParamValues.Select(GetParameterKeyName).ToList();

        var dependencies = new Dictionary<string, List<string>>();
        foreach (var p in formParamValues)
        {
            var key = GetParameterKeyName(p);
            dependencies[key] = p.IsCalculated && !string.IsNullOrEmpty(p.Formula)
                ? QCFormula.Formula.ExtractParameters(p.Formula)
                : new List<string>();
        }

        var reorderedCodes = QCFormula.Formula.ReorderParametersByDependencies(orderedCodes, dependencies);

        for (int i = 0; i < reorderedCodes.Count; i++)
        {
            var code = reorderedCodes[i];
            var fp = formParamValues.FirstOrDefault(p => GetParameterKeyName(p) == code);
            if (fp != null)
            {
                fp.NrOrdCalc = i + 1;
            }
        }
        await _context.SaveChangesAsync();
    }

    private async Task InternalValidateFormStructure(long formId, (long TestId, int KeyIdx)? targetParam = null)
    {
        var formParamValues = await _context.FormParamValues
            .Include(fp => fp.Test)
            .Include(fp => fp.TestValue)
            .Include(fp => fp.FormConditionEvals)
            .Where(fp => fp.FormId == formId)
            .OrderBy(fp => fp.NrOrd)
            .ToListAsync();

        if (!formParamValues.Any(p => !p.Test.IsParam && p.IsPublic))
        {
            throw new Exception("Form must contain at least one public test (!).");
        }

        string GetParameterKeyName(FormParamValue fp)
        {
            var code = TestValue.FormatTestCode(fp.Test, fp.TestValue);
            return code + (fp.Test.StructureTypeId == 2 ? "__" : "");
        }
        var availableCodes = formParamValues.Select(GetParameterKeyName).ToHashSet();

        foreach (var p in formParamValues)
        {
            var paramCode = TestValue.FormatTestCode(p.Test, p.TestValue);
            if (p.IsCalculated && !string.IsNullOrEmpty(p.Formula))
            {
                List<string> formulaParams;
                try { formulaParams = QCFormula.Formula.ExtractParameters(p.Formula); }
                catch (Exception e) { throw new Exception($"Syntax error in formula for '{paramCode}': {e.Message}"); }

                foreach (var fParam in formulaParams)
                {
                    if (!availableCodes.Contains(fParam))
                    {
                        var cleanCode = fParam.EndsWith("__") ? fParam.Substring(0, fParam.Length - 2) : fParam;
                        var expectedType = fParam.EndsWith("__") ? "array [[]]" : "scalar []";
                        throw new Exception($"Formula for '{paramCode}' references '{cleanCode}' as {expectedType}, but it's not found in the form.");
                    }
                }

                var returnType = QCFormula.Formula.GetFormulaReturnType(p.Formula);
                if (p.Test.StructureTypeId != 2 && returnType == FormulaReturnType.Array)
                    throw new Exception($"Calculated field '{paramCode}' is scalar but returns an array.");
                if (p.Test.StructureTypeId == 2 && returnType == FormulaReturnType.Scalar)
                    throw new Exception($"Calculated field '{paramCode}' is an array but returns a scalar.");
            }

            var shouldValidateCondition = !targetParam.HasValue || (p.TestId == targetParam.Value.TestId && p.KeyIdx == targetParam.Value.KeyIdx);
            if (shouldValidateCondition && p.HasCondition)
            {
                if (string.IsNullOrWhiteSpace(p.Condition))
                {
                    throw new Exception($"Condition is required for '{paramCode}' because Has Condition is enabled.");
                }

                try
                {
                    var condParams = QCFormula.Formula.ExtractParameters(p.Condition);
                    if (condParams.Any(cp => cp != "value"))
                    {
                        throw new Exception($"Invalid condition for '{paramCode}': only scalar parameter 'value' is allowed.");
                    }
                }
                catch (Exception ex)
                {
                    throw new Exception($"Invalid condition syntax for '{paramCode}': {ex.Message}");
                }

                if (p.FormConditionEvals == null || !p.FormConditionEvals.Any())
                {
                    throw new Exception($"The parameter '{paramCode}' does not have any verification tests (evaluations) defined. Please edit the parameter and add at least one evaluation.");
                }
            }
        }

        // Check for circular references
        try
        {
            var orderedCodes = formParamValues.Select(GetParameterKeyName).ToList();
            var dependencies = new Dictionary<string, List<string>>();
            foreach (var p in formParamValues)
            {
                var key = GetParameterKeyName(p);
                dependencies[key] = p.IsCalculated && !string.IsNullOrEmpty(p.Formula) 
                    ? QCFormula.Formula.ExtractParameters(p.Formula) 
                    : new List<string>();
            }
            QCFormula.Formula.ReorderParametersByDependencies(orderedCodes, dependencies);
        }
        catch (Exception e) { throw new Exception($"Structural error: {e.Message}"); }
    }

    // DELETE /forms/{id}/params/{testId}
    public async Task DeleteFormParamValue(long id, long testId) => await DeleteFormParamValue(id, testId, 0);

    // DELETE /forms/{id}/params/{testId}/{keyIdx}
    public async Task DeleteFormParamValue(long id, long testId, int keyIdx)
    {
        var form = await _context.Forms.FindAsync(id);
        if (form == null) throw new ArgumentException("Form not found");

        var formParam = await _context.FormParamValues
            .Include(p => p.Test)
            .Include(p => p.TestValue)
            .FirstOrDefaultAsync(p => p.FormId == id && p.TestId == testId && p.KeyIdx == keyIdx);
        if (formParam == null) return;

        if (form.IsValidated) throw new InvalidOperationException("Cannot delete parameters from a validated form.");

        var formParamCode = TestValue.FormatTestCode(formParam.Test, formParam.TestValue);

        if (form.IsSubmitted)
        {
            // 1. Cannot delete if it is the last public test
            if (!formParam.Test.IsParam && formParam.IsPublic)
            {
                var otherTestsCount = await _context.FormParamValues.CountAsync(fp => fp.FormId == id && (fp.TestId != testId || fp.KeyIdx != keyIdx) && !fp.Test.IsParam && fp.IsPublic);
                if (otherTestsCount == 0)
                {
                    throw new InvalidOperationException("A form must contain at least one public test. Cannot delete the last public test.");
                }
            }

            // 2. Cannot delete if referenced by other formulas
            var allOtherParams = await _context.FormParamValues
                .Include(fp => fp.Test)
                .Include(fp => fp.TestValue)
                .Where(fp => fp.FormId == id && (fp.TestId != testId || fp.KeyIdx != keyIdx) && fp.IsCalculated && !string.IsNullOrEmpty(fp.Formula))
                .ToListAsync();

            string GetParameterKeyName(FormParamValue fp)
            {
                var code = TestValue.FormatTestCode(fp.Test, fp.TestValue);
                return code + (fp.Test.StructureTypeId == 2 ? "__" : "");
            }
            var targetParamKey = GetParameterKeyName(formParam);
            foreach (var other in allOtherParams)
            {
                try
                {
                    var formulaParams = QCFormula.Formula.ExtractParameters(other.Formula!);
                    if (formulaParams.Contains(targetParamKey))
                    {
                        throw new InvalidOperationException($"Cannot delete '{formParamCode}' because it is referenced in the formula.");
                    }
                }
                catch (Exception ex) when (!(ex is InvalidOperationException))
                {
                    var searchCode = formParam.Test.StructureTypeId == 2 ? $"[[{formParamCode}]]" : $"[{formParamCode}]";
                    if (other.Formula!.Contains(searchCode))
                    {
                        throw new InvalidOperationException($"Cannot delete '{formParamCode}' because it is referenced in the formula.");
                    }
                }
            }
        }

        // Cascade delete related records manually
        var evalParams = await _context.FormEvalParams.Where(ep => ep.FormId == id && ep.TestId == testId && ep.Idx == keyIdx).ToListAsync();
        if (evalParams.Any()) _context.FormEvalParams.RemoveRange(evalParams);

        var measParams = await _context.MeasurementParams.Where(mp => mp.FormId == id && mp.TestId == testId && mp.Idx == keyIdx).ToListAsync();
        if (measParams.Any()) _context.MeasurementParams.RemoveRange(measParams);

        var condParams = await _context.FormConditionEvals.Where(ep => ep.FormId == id && ep.TestId == testId && ep.KeyIdx == keyIdx).ToListAsync();
        if (condParams.Any()) _context.FormConditionEvals.RemoveRange(condParams);

        _context.FormParamValues.Remove(formParam);
        await SaveChangesWithDetailedException();
        await UpdateCalculationOrder(id);

        if (form.IsSubmitted)
        {
            await RecalculateAllEvals(id);
        }
    }

    // PUT /forms/{id}/submit
    public async Task SubmitForm(long id, FormActionDto dto, long userId)
    {
        if (userId <= 0) throw new ArgumentException("User ID is required for submission");

        using var transaction = await _context.Database.BeginTransactionAsync();
        try
        {
            var formParamValues = await _context.FormParamValues
                .Include(fp => fp.Test)
                .Include(fp => fp.TestValue)
                .Where(fp => fp.FormId == id)
                .OrderBy(fp => fp.NrOrd)
                .ToListAsync();

            // 1. Must contain at least one public test
            if (!formParamValues.Any(p => !p.Test.IsParam && p.IsPublic))
            {
                throw new Exception("Form must contain at least one public test (!).");
            }

            string GetParameterKeyName(FormParamValue fp)
            {
                var code = TestValue.FormatTestCode(fp.Test, fp.TestValue);
                return code + (fp.Test.StructureTypeId == 2 ? "__" : "");
            }

            var availableCodes = formParamValues.Select(GetParameterKeyName).ToHashSet();
            var orderedCodes = formParamValues.Select(GetParameterKeyName).ToList();

            var dependencies = new Dictionary<string, List<string>>();
            foreach (var p in formParamValues)
            {
                var key = GetParameterKeyName(p);
                var paramCode = TestValue.FormatTestCode(p.Test, p.TestValue);
                if (p.IsCalculated && !string.IsNullOrEmpty(p.Formula))
                {
                    List<string> formulaParams;
                    try
                    {
                        formulaParams = QCFormula.Formula.ExtractParameters(p.Formula);
                        dependencies[key] = formulaParams;
                    }
                    catch (Exception e)
                    {
                        throw new Exception($"Syntax error in formula for '{paramCode}': {e.Message}");
                    }

                    // 2. All parameters referenced must be present in the form and have correct type
                    foreach (var fParam in formulaParams)
                    {
                        if (!availableCodes.Contains(fParam))
                        {
                            var cleanCode = fParam.EndsWith("__") ? fParam.Substring(0, fParam.Length - 2) : fParam;
                            var expectedType = fParam.EndsWith("__") ? "array [[]]" : "scalar []";
                            throw new Exception($"Formula for '{paramCode}' references '{cleanCode}' as {expectedType}, but it's not found in the form with that type.");
                        }
                    }

                    // 3. Check return type
                    var returnType = QCFormula.Formula.GetFormulaReturnType(p.Formula);
                    if (p.Test.StructureTypeId != 2 && returnType == FormulaReturnType.Array)
                    {
                        throw new Exception($"Calculated field '{paramCode}' is scalar but its formula returns an array.");
                    }
                    if (p.Test.StructureTypeId == 2 && returnType == FormulaReturnType.Scalar)
                    {
                        throw new Exception($"Calculated field '{paramCode}' is an array but its formula returns a scalar.");
                    }
                }
                else
                {
                    dependencies[key] = new List<string>();
                }
            }

            var form = await _context.Forms.FindAsync(id);
            if (form != null)
            {
                form.IsSubmitted = true;
                form.UserSubmittedId = userId;
                form.DateSubmitted = DateTime.UtcNow;
            }

            await SaveChangesWithDetailedException();
            await UpdateCalculationOrder(id);
            await transaction.CommitAsync();
        }
        catch (Exception)
        {
            await transaction.RollbackAsync();
            throw;
        }
    }

    // PUT /forms/{id}/validate
    public async Task ValidateForm(long id, FormActionDto dto, long userId, string clientIp = "127.0.0.1")
    {
        if (userId <= 0) throw new ArgumentException("User ID is required for validation");

        using var transaction = await _context.Database.BeginTransactionAsync();
        try
        {
            var form = await _context.Forms.FindAsync(id);
            if (form == null) throw new ArgumentException("Form not found");
            if (!form.IsSubmitted) throw new InvalidOperationException("Form must be submitted before validation");
            if (form.IsValidated) throw new InvalidOperationException("Form already validated");

            // 1. Perform all submission validations again
            await InternalValidateFormStructure(id);

            var formParamValues = await _context.FormParamValues
                .Include(p => p.Test)
                .Include(p => p.TestValue)
                .Include(p => p.FormConditionEvals)
                .Where(fp => fp.FormId == id)
                .ToListAsync();

            string GetParameterKeyName(FormParamValue fp)
            {
                var code = TestValue.FormatTestCode(fp.Test, fp.TestValue);
                return code + (fp.Test.StructureTypeId == 2 ? "__" : "");
            }

            foreach (var p in formParamValues)
            {
                var paramCode = TestValue.FormatTestCode(p.Test, p.TestValue);
                if (p.HasCondition && p.FormConditionEvals != null && p.FormConditionEvals.Any(e => !e.IsMatch))
                {
                    throw new Exception($"Validation test failed for '{paramCode}'. All condition verification tests must PASS.");
                }
            }
            
            // Validate: The form should have at least one public calculated test ('is_param' = false and 'is_public' = true)
            if (!formParamValues.Any(p => p.IsCalculated && !p.Test.IsParam && p.IsPublic))
            {
                throw new Exception("The form should have at least one public calculated test (!*).");
            }

            // 2. All tests in 'Test Data for Formula Validation' should be PASS (is_match)
            var evals = await _context.FormEvals.Include(e => e.FormEvalParams).Where(e => e.FormId == id).ToListAsync();
            if (!evals.Any())
            {
                throw new Exception("Form must have at least one validation test case before validation.");
            }

            var calculatedParams = formParamValues.Where(fp => fp.IsCalculated).ToList();

            foreach (var ev in evals)
            {
                foreach (var cp in calculatedParams)
                {
                    var result = ev.FormEvalParams.FirstOrDefault(p => p.TestId == cp.TestId && p.Idx == cp.KeyIdx);
                    var cpCode = TestValue.FormatTestCode(cp.Test, cp.TestValue);
                    
                    if (result == null)
                    {
                        throw new Exception($"Validation test case '{ev.Description}' is missing calculated result for '{cpCode}'. Run 'Save and Calculate' in that test case.");
                    }

                    if (!result.IsMatch)
                    {
                        throw new Exception($"Validation test case '{ev.Description}' has failing results for '{cpCode}'. All calculated tests must PASS.");
                    }
                }
            }

            // 3. Check for orphan private records (is_param = true OR is_public = false, and not used in any formula)
            // Exception: records with has_condition = true are valid even if not used in any formula
            var allUsedCodes = new HashSet<string>();
            foreach (var p in formParamValues.Where(fp => fp.IsCalculated && !string.IsNullOrEmpty(fp.Formula)))
            {
                try
                {
                    var deps = QCFormula.Formula.ExtractParameters(p.Formula!);
                    foreach (var d in deps) allUsedCodes.Add(d);
                }
                catch { /* Structural validation already covers syntax errors */ }
            }
            
            var orphanParams = formParamValues
                .Where(p => (p.Test.IsParam || !p.IsPublic) && !p.HasCondition)
                .Where(p => !allUsedCodes.Contains(GetParameterKeyName(p)))
                .ToList();

            if (orphanParams.Any())
            {
                var orphanCodes = string.Join(", ", orphanParams.Select(p => TestValue.FormatTestCode(p.Test, p.TestValue)));
                throw new Exception($"The following private parameters/tests are orphans (not used in any formula and without a condition): {orphanCodes}. Remove them, use them in a formula, add a condition, or make them public before validating.");
            }

            form.IsValidated = true;
            form.UserValidatedId = userId;
            form.DateValidated = DateTime.UtcNow;
            form.CommentsValidated = dto.CommentsValidated;

            var formGroup = await _context.FormGroups.FindAsync(form.FormGroupId);
            if (formGroup != null) formGroup.IsFormValidated = true;

            var testIds = formParamValues.Select(fp => fp.TestId).ToList();
            if (testIds.Count > 0)
            {
                var tests = await _context.Tests.Where(t => testIds.Contains(t.Id)).ToListAsync();
                foreach (var t in tests)
                {
                    if (!t.IsFormValidated)
                    {
                        t.IsFormValidated = true;
                        t.DateFormValidated = DateTime.UtcNow;
                    }
                }
            }

            await SaveChangesWithDetailedException();

            // Delete any record in form_params that does not have any corresponding records in form_param_values for this form
            var orphanFormParams = await _context.FormParams
                .Where(fp => fp.FormId == id && !_context.FormParamValues.Any(fpv => fpv.FormId == fp.FormId && fpv.TestId == fp.TestId))
                .ToListAsync();
            if (orphanFormParams.Any())
            {
                _context.FormParams.RemoveRange(orphanFormParams);
                await SaveChangesWithDetailedException();
            }

            await transaction.CommitAsync();

            await _signatureService.SignEntityAsync(
                "forms",
                id,
                userId,
                "Approval",
                clientIp,
                dto.CommentsValidated);
        }
        catch (Exception)
        {
            await transaction.RollbackAsync();
            throw;
        }
    }

    // PUT /forms/{id}/cancel
    public async Task CancelForm(long id, FormActionDto dto, long userId, string clientIp = "127.0.0.1")
    {
        if (userId <= 0) throw new ArgumentException("User ID is required for cancellation");

        var form = await _context.Forms.FindAsync(id);
        if (form == null) throw new ArgumentException("Form not found");
        if (form.IsCancelled) throw new InvalidOperationException("Form already cancelled");

        form.IsCancelled = true;
        form.UserCancelledId = userId;
        form.DateCancelled = DateTime.UtcNow;
        form.CommentsCancelled = dto.CommentsCancelled;

        await SaveChangesWithDetailedException();

        await _signatureService.SignEntityAsync(
            "forms",
            id,
            userId,
            "Cancellation",
            clientIp,
            dto.CommentsCancelled);
    }

    // PUT /forms/{id}/reactivate
    public async Task ReactivateForm(long id)
    {
        var form = await _context.Forms.FindAsync(id);
        if (form == null) throw new ArgumentException("Form not found");
        if (!form.IsCancelled) throw new InvalidOperationException("Form is not cancelled");

        form.IsCancelled = false;
        form.UserCancelledId = null;
        form.DateCancelled = null;
        form.CommentsCancelled = null;

        await SaveChangesWithDetailedException();
    }

    // POST /forms/{id}/duplicate
    public async Task<IdDto> DuplicateForm(long id, FormActionDto dto, long userId)
    {
        if (userId <= 0) throw new ArgumentException("User ID is required for duplication");

        using var transaction = await _context.Database.BeginTransactionAsync();
        try
        {
            var originalForm = await _context.Forms.FindAsync(id);
            if (originalForm == null) throw new ArgumentException("Original form not found");

            var newForm = new Form
            {
                FormGroupId = originalForm.FormGroupId,
                Version = $"{originalForm.Version} Copy",
                DaysActiveForEditing = originalForm.DaysActiveForEditing,
                CustomNav = originalForm.CustomNav,
                IsCustomized = originalForm.IsCustomized,
                IsSubmitted = true, // Start in Submitted state
                UserSubmittedId = userId,
                DateSubmitted = DateTime.UtcNow,
                IsValidated = false,
                IsCancelled = false
            };

            _context.Forms.Add(newForm);
            await SaveChangesWithDetailedException();

            // Copy Form Parameters
            var originalParams = await _context.FormParamValues
                .Include(fp => fp.FormConditionEvals)
                .Where(fp => fp.FormId == id)
                .ToListAsync();

            var addedTestIds = new HashSet<long>();
            foreach (var p in originalParams)
            {
                if (!addedTestIds.Contains(p.TestId))
                {
                    addedTestIds.Add(p.TestId);
                    _context.FormParams.Add(new FormParam
                    {
                        FormId = newForm.Id,
                        TestId = p.TestId
                    });
                }

                var newParam = new FormParamValue
                {
                    FormId = newForm.Id,
                    TestId = p.TestId,
                    KeyIdx = p.KeyIdx,
                    IsCalculated = p.IsCalculated,
                    Formula = p.Formula,
                    FormulaDependencies = p.FormulaDependencies,
                    CodeRelatedArrays = p.CodeRelatedArrays,
                    HasCondition = p.HasCondition,
                    Condition = p.Condition,
                    ConditionNote = p.ConditionNote,
                    IsRequired = p.IsRequired,
                    IsPublic = p.IsPublic,
                    DefaultValue = p.DefaultValue,
                    NrOrd = p.NrOrd,
                    NrOrdCalc = p.NrOrdCalc
                };
                _context.FormParamValues.Add(newParam);

                foreach (var ce in p.FormConditionEvals)
                {
                    _context.FormConditionEvals.Add(new FormConditionEval
                    {
                        FormId = newForm.Id,
                        TestId = ce.TestId,
                        KeyIdx = ce.KeyIdx,
                        Value = ce.Value,
                        Result = ce.Result,
                        ExpectedResult = ce.ExpectedResult,
                        IsMatch = ce.IsMatch,
                        Note = ce.Note
                    });
                }
            }

            // Copy Evaluation Test Cases (Test Data for Formula Validation)
            var originalEvals = await _context.FormEvals.Include(e => e.FormEvalParams).Where(e => e.FormId == id).ToListAsync();
            foreach (var ev in originalEvals)
            {
                var newEval = new FormEval
                {
                    FormId = newForm.Id,
                    Description = ev.Description
                };
                _context.FormEvals.Add(newEval);
                await SaveChangesWithDetailedException(); // Save to get the newEval.Id

                foreach (var ep in ev.FormEvalParams)
                {
                    _context.FormEvalParams.Add(new FormEvalParam
                    {
                        EvalId = newEval.Id,
                        FormId = newForm.Id,
                        TestId = ep.TestId,
                        Idx = ep.Idx,
                        Value = ep.Value,
                        ExpectedValue = ep.ExpectedValue,
                        IsMatch = ep.IsMatch
                    });
                }
            }

            await SaveChangesWithDetailedException();
            await transaction.CommitAsync();

            return new() { Id = newForm.Id };
        }
        catch (Exception)
        {
            await transaction.RollbackAsync();
            throw;
        }
    }

    public async Task ValidateFormula(long formId, long testId, bool isCalculated, string? formula, int keyIdx = 0)
    {
        await ValidateFormParamFormula(formId, testId, isCalculated, formula, keyIdx: keyIdx);
    }

    public async Task<Dictionary<string, object>> EvaluateFormCalculations(long formId, Dictionary<string, object> measurementData)
    {
        var formParamValues = await _context.FormParamValues
            .Include(fp => fp.TestValue)
                .ThenInclude(tv => tv.Test)
            .Where(fp => fp.FormId == formId)
            .OrderBy(fp => fp.NrOrd)
            .ToListAsync();

        // Prepare computationData (Formulas)
        var computationData = new Dictionary<string, FormulaInfo>();
        var calculatedParams = formParamValues.Where(p => p.IsCalculated).ToList();
        var computationResult = new Dictionary<string, object?>();

        foreach (var p in calculatedParams)
        {
            if (!string.IsNullOrEmpty(p.Formula))
            {
                var deps = !string.IsNullOrEmpty(p.FormulaDependencies)
                    ? p.FormulaDependencies.Split(',', StringSplitOptions.RemoveEmptyEntries).Select(d => d.Trim()).ToList()
                    : new List<string>();

                var code = TestValue.FormatTestCode(p.Test, p.TestValue);
                computationData[code] = new FormulaInfo
                {
                    Formula = p.Formula,
                    Dependencies = deps,
                    ReturnType = QCFormula.Formula.GetFormulaReturnType(p.Formula)
                };

                if (p.Test.StructureTypeId == 3) {
                    if (!computationResult.ContainsKey(p.Test.Code)) {
                        computationResult.Add(p.Test.Code, new Dictionary<string, decimal?>());
                    }
                    ((Dictionary<string, decimal?>)computationResult[p.Test.Code]).Add(p.TestValue.Key, null);
                } else {
                    computationResult.Add(p.Test.Code, null);
                }
            }
        }

        // Prepare orderedParameters
        var orderedParameters = formParamValues
            .Where(p => !p.IsCalculated || !string.IsNullOrEmpty(p.Formula))
            .OrderBy(p => p.NrOrdCalc)
            .Select(p => TestValue.FormatTestCode(p.Test, p.TestValue))
            .ToList();

        // Prepare relatedParameterArrays
        var relatedParameterArrays = formParamValues
            .Where(p => !p.IsCalculated && p.Test.StructureTypeId == 2 && !string.IsNullOrEmpty(p.CodeRelatedArrays))
            .GroupBy(p => p.CodeRelatedArrays!)
            .ToDictionary(g => g.Key, g => g.Select(p => p.Test.Code).ToList());

        try
        {
            var measurementDataFlat = FormEvalMapper.FlattenNestedDictionaries(measurementData);
            var result = QCFormula.FormEvaluator.EvaluateForm(measurementDataFlat, computationData, orderedParameters, relatedParameterArrays);
            computationResult = FormEvalMapper.RestoreFromFlatDict(computationResult, result!);
            return computationResult!;
        }
        catch (Exception ex)
        {
            throw new Exception($"Evaluation error: {ex.Message}", ex);
        }
    }

    private async Task ValidateFormParamFormula(long formId, long testId, bool isCalculated, string? formula, Form? form = null, Test? test = null, int keyIdx = 0)
    {
        form ??= await _context.Forms.FindAsync(formId);
        if (form == null) throw new ArgumentException("Form not found");

        if (isCalculated)
        {
            if (string.IsNullOrWhiteSpace(formula))
            {
                throw new ArgumentException("Formula is required for calculated parameters.");
            }

            test ??= await _context.Tests.FindAsync(testId);
            if (test == null) throw new ArgumentException("Test not found");

            List<string> formulaParams;
            try
            {
                formulaParams = QCFormula.Formula.ExtractParameters(formula);
            }
            catch (Exception ex)
            {
                throw new Exception($"Syntax error: {ex.Message}");
            }

            // Check dependencies
            var formParamValues = await _context.FormParamValues
                .Include(fp => fp.Test)
                .Include(fp => fp.TestValue)
                .Where(fp => fp.FormId == formId)
                .ToListAsync();

            string GetParameterKeyName(FormParamValue fp)
            {
                var code = TestValue.FormatTestCode(fp.Test, fp.TestValue);
                return code + (fp.Test.StructureTypeId == 2 ? "__" : "");
            }
            var availableCodes = formParamValues.Select(GetParameterKeyName).ToHashSet();
            
            foreach (var fParam in formulaParams)
            {
                if (!availableCodes.Contains(fParam))
                {
                    var cleanCode = fParam.EndsWith("__") ? fParam.Substring(0, fParam.Length - 2) : fParam;
                    var expectedType = fParam.EndsWith("__") ? "Array [[]]" : "Scalar []";
                    throw new Exception($"Dependency '{cleanCode}' as {expectedType} not found in form.");
                }
            }

            // Cyclic dependency check
            var allDependencies = new Dictionary<string, List<string>>();
            foreach (var fp in formParamValues)
            {
                if (!fp.IsCalculated) continue;
                
                string currentKey = GetParameterKeyName(fp);
                List<string> deps;
                
                if (fp.TestId == testId && fp.KeyIdx == keyIdx)
                {
                    deps = formulaParams;
                }
                else
                {
                    if (string.IsNullOrEmpty(fp.Formula))
                    {
                        deps = new List<string>();
                    }
                    else
                    {
                        try {
                            deps = QCFormula.Formula.ExtractParameters(fp.Formula);
                        } catch {
                            deps = new List<string>();
                        }
                    }
                }
                allDependencies[currentKey] = deps;
            }
            
            // If we are adding a new parameter that is not yet in formParamValues
            TestValue? testVal = null;
            if (test.StructureTypeId == 3)
            {
                testVal = await _context.TestValues.FirstOrDefaultAsync(tv => tv.TestId == test.Id && tv.KeyIdx == keyIdx);
            }
            string validatingKey = TestValue.FormatTestCode(test, testVal) + (test.StructureTypeId == 2 ? "__" : "");
            if (!allDependencies.ContainsKey(validatingKey))
            {
                allDependencies[validatingKey] = formulaParams;
            }

            if (QCFormula.DependencyResolver.FindCyclicDependencies(allDependencies))
            {
                throw new Exception("Cyclic dependency detected in formula.");
            }

            try
            {
                var returnType = QCFormula.Formula.GetFormulaReturnType(formula);
                if (test.StructureTypeId != 2 && returnType == FormulaReturnType.Array)
                {
                    throw new Exception($"Expected type is Scalar, but formula returns an Array.");
                }
                if (test.StructureTypeId == 2 && returnType == FormulaReturnType.Scalar)
                {
                    throw new Exception($"Expected type is Array, but formula returns a Scalar.");
                }
            }
            catch (Exception ex)
            {
                if (ex.Message.Contains("Expected type is")) throw;
                throw new Exception($"Evaluation error: {ex.Message}");
            }
        }
    }

    private async Task SaveChangesWithDetailedException()
    {
        try
        {
            await _context.SaveChangesAsync();
        }
        catch (DbUpdateException ex)
        {
            var innerMessage = ex.InnerException?.Message ?? ex.Message;
            throw new Exception($"Database update error: {innerMessage}");
        }
        catch (Exception ex)
        {
            throw new Exception($"Error saving changes: {ex.Message}");
        }
    }

    public async Task ValidateCondition(string condition)
    {
        ValidateSpecTestCondition(condition);
        await Task.CompletedTask;
    }

    private void ValidateSpecTestCondition(string condition)
    {
        if (string.IsNullOrWhiteSpace(condition))
        {
            throw new ArgumentException("Condition is required.");
        }

        try
        {
            var returnType = QCFormula.Formula.GetFormulaReturnType(condition);
            if (returnType == FormulaReturnType.Array)
            {
                throw new ArgumentException("Condition formula must return a scalar value, but returns an array.");
            }

            QCFormula.Formula.EvaluateFormula(condition, new Dictionary<string, decimal> { { "value", 1.0m } });
        }
        catch (Exception ex)
        {
            string msg = ex.Message;
            if (msg.StartsWith("Condition formula must return") || msg.StartsWith("Invalid condition:"))
            {
                throw new ArgumentException(msg);
            }
            if (msg.Contains("Syntax error") || msg.Contains("Invalid syntax"))
            {
                throw new ArgumentException($"Invalid formula syntax: {msg}");
            }
            if (msg.StartsWith("Evaluation error:"))
            {
                throw new ArgumentException(msg);
            }
            throw new ArgumentException($"Evaluation error: {msg}");
        }
    }

    private void RecalculateFormConditionEvaluations(string? condition, List<FormConditionEval> evals)
    {
        if (string.IsNullOrWhiteSpace(condition))
        {
            foreach (var eval in evals)
            {
                eval.Result = null;
                eval.IsMatch = false;
            }
            return;
        }

        foreach (var eval in evals)
        {
            var parameters = new Dictionary<string, decimal> { { "value", eval.Value } };
            try
            {
                var result = QCFormula.Formula.EvaluateFormula(condition, parameters);
                if (result is decimal d)
                {
                    eval.Result = (decimal)d;
                    eval.IsMatch = ((decimal)d == eval.ExpectedResult);
                }
                else if (result is bool b)
                {
                    eval.Result = b ? 1.0m : 0.0m;
                    eval.IsMatch = ((b ? 1.0m : 0.0m) == eval.ExpectedResult);
                }
                else if (result is long i)
                {
                    eval.Result = (decimal)i;
                    eval.IsMatch = ((decimal)i == eval.ExpectedResult);
                }
                else
                {
                    eval.Result = null;
                    eval.IsMatch = false;
                }
            }
            catch
            {
                eval.Result = null;
                eval.IsMatch = false;
            }
        }
    }
}
