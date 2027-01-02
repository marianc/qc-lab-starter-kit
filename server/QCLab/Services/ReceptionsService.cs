using Microsoft.EntityFrameworkCore;
using QCLab.Client.Dtos;
using QCLab.Client.Services.Interfaces;
using QCLab.Models;
using QCFormula;
using QCLab.Utils;

namespace QCLab.Services;

public class ReceptionsService : IReceptionsService
{
    private readonly QualityControlContext _context;
    private readonly IFormsService _formsService;
    private readonly ICertificatesService _certificatesService;
    private readonly ElectronicSignatureService _signatureService;
    private readonly IMeasurementsService _measurementsService;

    public ReceptionsService(QualityControlContext context, IFormsService formsService, ICertificatesService certificatesService, ElectronicSignatureService signatureService, IMeasurementsService measurementsService)
    {
        _context = context;
        _formsService = formsService;
        _certificatesService = certificatesService;
        _signatureService = signatureService;
        _measurementsService = measurementsService;
    }

    private async Task<MeasurementParamDetailDto?> GetMeasurementParamData(long measurementId)
    {
        var measurement = await _context.Measurements
            .Include(m => m.UserUpdated)
            .Include(m => m.UserReported)
            .FirstOrDefaultAsync(m => m.Id == measurementId);

        if (measurement != null && measurement.FormId.HasValue)
        {
            var dto = new MeasurementParamDetailDto
            {
                Id = measurement.Id,
                ReceptionId = measurement.ReceptionId,
                FormId = measurement.FormId.Value,
                Comments = measurement.Comments,
                IsReported = measurement.IsReported,
                IsReadonly = measurement.IsReadonly,
                UserUpdatedId = measurement.UserUpdatedId,
                UserUpdatedTag = measurement.UserUpdated?.Tag,
                UserReportedTag = measurement.UserReported?.Tag,
                DateUpdated = measurement.DateUpdated,
                MeasurementData = new Dictionary<string, object?>(),
                CalculatedResults = new Dictionary<string, object?>()
            };

            var formId = measurement.FormId.Value;
            var formParamsSchema = await _formsService.GetFormParamValues(formId);

            var measurementParamsRows = await _context.MeasurementParams
                .Where(mp => mp.MeasurementId == measurementId && mp.FormId == formId)
                .ToListAsync();

            var flatParams = measurementParamsRows.Select(mp => new MeasurementFlatData { 
                TestId = mp.TestId, 
                Idx = mp.Idx, 
                Value = mp.Value
            }).ToList();

            var measurementDataDict = FormEvalMapper.MapFlatToDict(flatParams, formParamsSchema.Where(fps => !fps.IsCalculated).ToList());
            dto.MeasurementData = measurementDataDict;

            var calculatedResultsDict = FormEvalMapper.MapFlatToDict(flatParams, formParamsSchema.Where(fps => fps.IsCalculated).ToList());
            dto.CalculatedResults = calculatedResultsDict;

            var flatCondParams = measurementParamsRows.Select(mp => new MeasurementFlatData { 
                TestId = mp.TestId, 
                Idx = mp.Idx, 
                Value = mp.IsConformingCondition ? 1m : 0m
            }).ToList();

            var condDataDict = FormEvalMapper.MapFlatToDict(flatCondParams, formParamsSchema.Where(fps => fps.HasCondition).ToList());

            foreach (var param in formParamsSchema)
            {
                if (param.HasCondition && !string.IsNullOrEmpty(param.Condition))
                {
                    object? condVal = condDataDict.TryGetValue(param.Code, out var cval) ? cval : null;
                    dto.ConditionPass[param.Code] = FormEvalMapper.ConvertToConditionPassValue(condVal);
                }
            }

            return dto;
        }
        return null;
    }

    private async Task<HashSet<(long TestId, int KeyIdx)>> GetApplicableTestKeysAsync(Reception reception)
    {
        var applicableTestKeys = new HashSet<(long TestId, int KeyIdx)>();

        if (reception.TypeId == 1 || reception.TypeId == 2)
        {
            if (reception.ControlCodeId.HasValue)
            {
                var controlCode = await _context.ControlCodes.FindAsync(reception.ControlCodeId.Value);
                if (controlCode != null)
                {
                    var materialTests = await _context.MaterialTests
                        .Where(mt => mt.MaterialId == controlCode.MaterialId)
                        .Select(mt => new { mt.TestId, mt.KeyIdx })
                        .ToListAsync();
                    foreach (var mt in materialTests) applicableTestKeys.Add((mt.TestId, mt.KeyIdx));
                }
            }
        }
        else if (reception.TypeId == 3)
        {
            if (reception.CategoryId.HasValue)
            {
                var categoryTests = await _context.CategoryTests
                    .Where(ct => ct.CategoryId == reception.CategoryId.Value)
                    .Select(ct => new { ct.TestId, ct.KeyIdx })
                    .ToListAsync();
                foreach (var ct in categoryTests) applicableTestKeys.Add((ct.TestId, ct.KeyIdx));
            }
        }

        return applicableTestKeys;
    }

    // GET /receptions/:reception_id/applicable_forms
    public async Task<List<ApplicableFormDto>> GetApplicableForms(long reception_id)
    {
        var reception = await _context.Receptions.FindAsync(reception_id);
        if (reception == null) throw new ArgumentException("Reception not found");

        var applicableTestKeys = await GetApplicableTestKeysAsync(reception);

        var allForms = await _context.Forms
            .Include(f => f.FormGroup)
            .Where(f => !f.IsCancelled && f.IsSubmitted)
            .ToListAsync();

        var applicableForms = new List<ApplicableFormDto>();

        foreach (var form in allForms)
        {
            var formTestKeys = await _context.FormParamValues
                .Where(fp => fp.FormId == form.Id && !fp.Test.IsParam && fp.IsPublic)
                .Select(fp => new { fp.TestId, fp.KeyIdx })
                .ToListAsync();

            if (formTestKeys.All(k => applicableTestKeys.Contains((k.TestId, k.KeyIdx))))
            {
                applicableForms.Add(new ApplicableFormDto
                {
                    Id = form.Id,
                    Name = $"{form.FormGroup.Name} ({form.Version})",
                    IsCustomized = form.IsCustomized,
                    CustomNav = form.CustomNav,
                    IsCancelled = form.IsCancelled,
                    IsSubmitted = form.IsSubmitted,
                    IsValidated = form.IsValidated
                });
            }
        }

        return applicableForms;
    }

    // GET /receptions
    public async Task<PaginatedReceptionsDto> GetAllReceptions(
        int page,
        int per_page,
        long userId,
        bool isLabPers,
        long? submitted_by,
        long? type_id,
        long? material_id,
        string? report_submitted,
        string? status,
        int? submission_year,
        int? submission_month)
    {
        var query = _context.Receptions
            .Include(r => r.Type)
            .Include(r => r.ControlCode)
                .ThenInclude(cc => cc.Material)
            .Include(r => r.Category)
            .Include(r => r.UserSubmitted)
            .Include(r => r.UserReceived)
            .Include(r => r.UserRejected)
            .Include(r => r.Reports)
            .AsQueryable();

        if (isLabPers)
        {
            query = query.Where(r => r.UserSubmittedId == userId || r.UserReceivedId == userId || r.UserRejectedId == userId || r.IsSubmitted);
        }
        else
        {
            query = query.Where(r => r.UserSubmittedId == userId || r.UserReceivedId == userId || r.UserRejectedId == userId);
        }

        if (submitted_by.HasValue)
        {
            query = query.Where(r => r.UserSubmittedId == submitted_by);
        }

        if (type_id.HasValue)
        {
            query = query.Where(r => r.TypeId == type_id);
        }

        if (material_id.HasValue)
        {
            query = query.Where(r => r.ControlCode != null && r.ControlCode.MaterialId == material_id);
        }

        if (report_submitted == "true")
        {
            query = query.Where(r => r.Reports.Any(rep => !rep.IsCancelled));
        }
        else if (report_submitted == "false")
        {
            query = query.Where(r => !r.Reports.Any(rep => !rep.IsCancelled));
        }

        if (!string.IsNullOrEmpty(status))
        {
            if (status == "Pending")
            {
                query = query.Where(r => !r.IsSubmitted && !r.IsReceived && !r.IsRejected);
            }
            else if (status == "Submitted")
            {
                query = query.Where(r => r.IsSubmitted && !r.IsReceived && !r.IsRejected);
            }
            else if (status == "Received")
            {
                query = query.Where(r => r.IsReceived);
            }
            else if (status == "Rejected")
            {
                query = query.Where(r => r.IsRejected);
            }
        }

        if (submission_year.HasValue)
        {
            query = query.Where(r => r.DateSubmitted.HasValue && r.DateSubmitted.Value.Year == submission_year.Value);
        }

        if (submission_month.HasValue)
        {
            query = query.Where(r => r.DateSubmitted.HasValue && r.DateSubmitted.Value.Month == submission_month.Value);
        }

        var totalRecords = await query.CountAsync();
        var totalPages = (long)Math.Ceiling((double)totalRecords / per_page);

        var receptions = await query
            .OrderByDescending(r => r.Id)
            .Skip((page - 1) * per_page)
            .Take(per_page)
            .ToListAsync();

        var formattedReceptions = receptions.Select(r =>
        {
            string? materialName = r.MaterialName;
            if ((r.TypeId == 1 || r.TypeId == 2) && r.ControlCode != null && r.ControlCode.Material != null)
            {
                materialName = r.ControlCode.Material.Name;
            }

            string statusStr = "Pending";
            if (r.IsRejected) statusStr = "Rejected";
            else if (r.IsReceived) statusStr = "Received";
            else if (r.IsSubmitted) statusStr = "Submitted";

            return new ReceptionDto
            {
                Id = r.Id,
                TypeId = r.TypeId,
                ReceptionTypeName = r.Type.Name,
                ControlCodeId = r.ControlCodeId,
                MaterialName = materialName,
                ControlCodeName = r.ControlCode?.Code,
                CommentsSubmitted = r.CommentsSubmitted,
                CategoryId = r.CategoryId,
                CategoryName = r.Category?.Name,
                IsSubmitted = r.IsSubmitted,
                UserSubmittedId = r.UserSubmittedId,
                UserSubmittedTag = r.UserSubmitted?.Tag,
                DateSubmitted = r.DateSubmitted,
                IsReceived = r.IsReceived,
                UserReceivedId = r.UserReceivedId,
                UserReceivedTag = r.UserReceived?.Tag,
                DateReceived = r.DateReceived,
                CommentsReceived = r.CommentsReceived,
                IsRejected = r.IsRejected,
                UserRejectedId = r.UserRejectedId,
                UserRejectedTag = r.UserRejected?.Tag,
                DateRejected = r.DateRejected,
                CommentsRejected = r.CommentsRejected,
                ReportSubmitted = r.Reports.Any(rep => !rep.IsCancelled),
                Status = statusStr
            };
        }).ToList();

        return new PaginatedReceptionsDto
        {
            Receptions = formattedReceptions,
            TotalPages = totalPages,
            CurrentPage = page,
            TotalCount = totalRecords
        };
    }

    // GET /receptions/:reception_id
    public async Task<ReceptionDetailDto?> GetReception(long reception_id)
    {
        var reception = await _context.Receptions
            .Include(r => r.Type)
            .Include(r => r.ControlCode)
                .ThenInclude(cc => cc.Material)
            .Include(r => r.Category)
            .Include(r => r.UserSubmitted)
            .Include(r => r.UserReceived)
            .Include(r => r.UserRejected)
            .Include(r => r.ReceptionTests)
            .FirstOrDefaultAsync(r => r.Id == reception_id);

        if (reception == null) return null;

        string? materialName = reception.MaterialName;
        if ((reception.TypeId == 1 || reception.TypeId == 2) && reception.ControlCode != null && reception.ControlCode.Material != null)
        {
            materialName = reception.ControlCode.Material.Name;
        }

        string statusStr = "Pending";
        if (reception.IsRejected) statusStr = "Rejected";
        else if (reception.IsReceived) statusStr = "Received";
        else if (reception.IsSubmitted) statusStr = "Submitted";

        var dto = new ReceptionDetailDto
        {
            Id = reception.Id,
            TypeId = reception.TypeId,
            ReceptionTypeName = reception.Type.Name,
            ControlCodeId = reception.ControlCodeId,
            MaterialId = reception.ControlCode?.Material?.Id,
            MaterialName = materialName,
            ControlCodeName = reception.ControlCode?.Code,
            CommentsSubmitted = reception.CommentsSubmitted,
            CategoryId = reception.CategoryId,
            CategoryName = reception.Category?.Name,
            IsSubmitted = reception.IsSubmitted,
            UserSubmittedId = reception.UserSubmittedId,
            UserSubmittedTag = reception.UserSubmitted?.Tag,
            DateSubmitted = reception.DateSubmitted,
            IsReceived = reception.IsReceived,
            UserReceivedId = reception.UserReceivedId,
            UserReceivedTag = reception.UserReceived?.Tag,
            DateReceived = reception.DateReceived,
            CommentsReceived = reception.CommentsReceived,
            IsRejected = reception.IsRejected,
            UserRejectedId = reception.UserRejectedId,
            UserRejectedTag = reception.UserRejected?.Tag,
            DateRejected = reception.DateRejected,
            CommentsRejected = reception.CommentsRejected,
            Status = statusStr,
            ApplicableForms = new List<long>(),
            ApplicableTests = new List<long>(),
            ReceptionTests = (reception.TypeId == 2 || reception.TypeId == 3)
                ? reception.ReceptionTests
                    .Select(rt => new TestValueKeyDto { TestId = rt.TestId, KeyIdx = rt.KeyIdx })
                    .ToList()
                : null
        };

        // Calculate applicable tests and forms
        var applicableTestKeys = await GetApplicableTestKeysAsync(reception);

        dto.ApplicableTests = applicableTestKeys.Select(k => k.TestId).Distinct().ToList();
        dto.ApplicableTestKeys = applicableTestKeys
            .Select(k => new TestValueKeyDto { TestId = k.TestId, KeyIdx = k.KeyIdx })
            .ToList();

        var allForms = await _context.Forms
            .Where(f => !f.IsCancelled && f.IsSubmitted)
            .ToListAsync();

        foreach (var form in allForms)
        {
            var formTestKeys = await _context.FormParamValues
                .Where(fp => fp.FormId == form.Id && !fp.Test.IsParam && fp.IsPublic)
                .Select(fp => new { fp.TestId, fp.KeyIdx })
                .ToListAsync();

            if (formTestKeys.All(k => applicableTestKeys.Contains((k.TestId, k.KeyIdx))))
            {
                dto.ApplicableForms.Add(form.Id);
            }
        }

        return dto;
    }

    // POST /receptions
    public async Task<IdDto> CreateReception(CreateReceptionDto dto, long userId)
    {
        var reception = new Reception
        {
            TypeId = dto.TypeId,
            ControlCodeId = dto.ControlCodeId,
            CategoryId = dto.CategoryId,
            CommentsSubmitted = dto.CommentsSubmitted,
            MaterialName = dto.MaterialName,
            UserSubmittedId = userId,
            DateSubmitted = DateTime.UtcNow
        };

        _context.Receptions.Add(reception);
        await _context.SaveChangesAsync();

        return new() { Id = reception.Id };
    }

    // PUT /receptions/:reception_id
    public async Task UpdateReception(long reception_id, UpdateReceptionDto dto, long userId)
    {
        var reception = await _context.Receptions.FindAsync(reception_id);
        if (reception == null) throw new ArgumentException("Reception not found");

        reception.TypeId = dto.TypeId;
        reception.ControlCodeId = dto.ControlCodeId;
        reception.CategoryId = dto.CategoryId;
        reception.CommentsSubmitted = dto.CommentsSubmitted;
        reception.MaterialName = dto.MaterialName;

        if (!reception.IsSubmitted)
        {
            reception.UserSubmittedId = userId;
            reception.DateSubmitted = DateTime.UtcNow;
        }

        await _context.SaveChangesAsync();
    }

    // GET /receptions/:reception_id/tests
    public async Task<List<ReceptionTestDto>> GetReceptionTests(long reception_id)
    {
        var receptionTests = await _context.ReceptionTests
            .Where(rt => rt.ReceptionId == reception_id && !rt.Test.IsParam)
            .Include(rt => rt.Test)
            .Include(rt => rt.TestValue)
            .OrderBy(rt => rt.Test.NrOrd)
            .ThenBy(rt => rt.KeyIdx)
            .ToListAsync();

        return receptionTests
            .Select(rt => new ReceptionTestDto
            {
                Id = rt.TestId,
                KeyIdx = rt.KeyIdx,
                Name = TestValue.FormatTestName(rt.Test, rt.TestValue)
            })
            .ToList();
    }

    // PUT /receptions/:reception_id/tests
    public async Task UpdateReceptionTests(long reception_id, UpdateReceptionTestsDto dto)
    {
        var reception = await _context.Receptions
            .Include(r => r.ReceptionTests)
            .FirstOrDefaultAsync(r => r.Id == reception_id);
        if (reception == null) throw new ArgumentException("Reception not found");

        var desiredKeys = (dto.Tests ?? new List<TestValueKeyDto>())
            .Select(t => (t.TestId, t.KeyIdx))
            .ToHashSet();

        var toRemove = reception.ReceptionTests
            .Where(rt => !desiredKeys.Contains((rt.TestId, rt.KeyIdx)))
            .ToList();
        if (toRemove.Count > 0)
        {
            _context.ReceptionTests.RemoveRange(toRemove);
        }

        var existingKeys = reception.ReceptionTests
            .Select(rt => (rt.TestId, rt.KeyIdx))
            .ToHashSet();
        var missingKeys = desiredKeys
            .Where(k => !existingKeys.Contains(k))
            .ToList();

        if (missingKeys.Count > 0)
        {
            var testIds = missingKeys.Select(k => k.TestId).Distinct().ToList();
            var validTestValues = await _context.TestValues
                .Where(tv => testIds.Contains(tv.TestId))
                .Select(tv => new { tv.TestId, tv.KeyIdx })
                .ToListAsync();
            var validKeySet = validTestValues.Select(tv => (tv.TestId, tv.KeyIdx)).ToHashSet();

            foreach (var (testId, keyIdx) in missingKeys)
            {
                if (validKeySet.Contains((testId, keyIdx)))
                {
                    reception.ReceptionTests.Add(new ReceptionTest
                    {
                        ReceptionId = reception_id,
                        TestId = testId,
                        KeyIdx = keyIdx
                    });
                }
            }
        }

        await _context.SaveChangesAsync();
    }

    // PUT /receptions/:reception_id/submit
    public async Task SubmitReception(long reception_id, SubmitReceptionDto dto, long userId)
    {
        if (userId == 0) throw new ArgumentException("User ID is required for submission");

        var reception = await _context.Receptions.FindAsync(reception_id);
        if (reception == null) throw new ArgumentException("Reception not found");
        if (reception.IsSubmitted) throw new InvalidOperationException("Reception already submitted");

        reception.IsSubmitted = true;
        reception.UserSubmittedId = userId;
        reception.DateSubmitted = DateTime.UtcNow;
        reception.CommentsSubmitted = dto.Comments;

        await _context.SaveChangesAsync();
    }

    public async Task CancelSubmission(long reception_id)
    {
        var reception = await _context.Receptions.FindAsync(reception_id);
        if (reception == null) throw new ArgumentException("Reception not found");
        if (!reception.IsSubmitted) throw new InvalidOperationException("Reception not submitted");
        if (reception.IsReceived || reception.IsRejected) throw new InvalidOperationException("Cannot cancel submission: reception already processed (received or rejected)");

        reception.IsSubmitted = false;
        await _context.SaveChangesAsync();
    }

    // PUT /receptions/:reception_id/receive
    public async Task ReceiveReception(long reception_id, ReceiveReceptionDto dto, long userId)
    {
        if (userId == 0) throw new ArgumentException("User ID is required");

        using var transaction = await _context.Database.BeginTransactionAsync();
        try
        {
            var reception = await _context.Receptions.FindAsync(reception_id);
            if (reception == null) throw new ArgumentException("Reception not found");
            if (!reception.IsSubmitted) throw new InvalidOperationException("Reception not submitted yet");
            if (reception.IsReceived || reception.IsRejected) throw new InvalidOperationException("Reception already processed (received or rejected)");

            reception.IsReceived = true;
            reception.UserReceivedId = userId;
            reception.DateReceived = DateTime.UtcNow;
            reception.CommentsReceived = dto.Comments;

            if (reception.ControlCodeId.HasValue)
            {
                var cc = await _context.ControlCodes.FindAsync(reception.ControlCodeId.Value);
                if (cc != null) cc.IsReceptionReceived = true;
            }

            await _context.SaveChangesAsync();
            await transaction.CommitAsync();
        }
        catch (Exception ex)
        {
            await transaction.RollbackAsync();
            throw ex;
        }
    }

    // PUT /receptions/:reception_id/reject
    public async Task RejectReception(long reception_id, RejectReceptionDto dto, long userId)
    {
        if (userId == 0) throw new ArgumentException("User ID is required");
        if (string.IsNullOrEmpty(dto.Reason)) throw new ArgumentException("Reason for rejection is required");

        var reception = await _context.Receptions.FindAsync(reception_id);
        if (reception == null) throw new ArgumentException("Reception not found");
        if (!reception.IsSubmitted) throw new InvalidOperationException("Reception not submitted yet");
        if (reception.IsReceived || reception.IsRejected) throw new InvalidOperationException("Reception already processed (received or rejected)");

        reception.IsRejected = true;
        reception.UserRejectedId = userId;
        reception.DateRejected = DateTime.UtcNow;
        reception.CommentsRejected = dto.Reason;

        await _context.SaveChangesAsync();
    }

    // GET /receptions/:reception_id/reports
    public async Task<List<ReportSummaryDto>> GetReceptionReports(long reception_id)
    {
        var reports = await _context.Reports
            .Include(r => r.UserSubmitted)
            .Include(r => r.UserCancelled)
            .Where(r => r.ReceptionId == reception_id)
            .OrderByDescending(r => r.Id)
            .Select(r => new ReportSummaryDto
            {
                Id = r.Id,
                DateSubmitted = r.DateSubmitted,
                UserSubmittedTag = r.UserSubmitted != null ? r.UserSubmitted.Tag : null,
                CommentsSubmitted = r.CommentsSubmitted,
                ReportReplacedId = r.ReportReplacedId,
                DateCancelled = r.DateCancelled,
                UserCancelledTag = r.UserCancelled != null ? r.UserCancelled.Tag : null,
                CommentsCancelled = r.CommentsCancelled
            })
            .ToListAsync();

        return reports;
    }

    // POST /receptions/:reception_id/create_report
    public async Task<IdDto> CreateReport(long reception_id, CreateReportDto dto, long userId, string clientIp = "127.0.0.1")
    {
        if (userId == 0) throw new ArgumentException("User ID is required");

        using var transaction = await _context.Database.BeginTransactionAsync();
        try
        {
            var existingReport = await _context.Reports.FirstOrDefaultAsync(r => r.ReceptionId == reception_id && !r.IsCancelled);
            long? reportReplacedId = null;

            if (existingReport != null)
            {
                reportReplacedId = existingReport.Id;
                existingReport.IsCancelled = true;
                existingReport.UserCancelledId = userId;
                existingReport.DateCancelled = DateTime.UtcNow;
                existingReport.CommentsCancelled = $"Replaced by new report for reception {reception_id}";
            }

            var newReport = new Report
            {
                ReceptionId = reception_id,
                IsSubmitted = true,
                UserSubmittedId = userId,
                DateSubmitted = DateTime.UtcNow,
                CommentsSubmitted = dto.Comments,
                ReportReplacedId = reportReplacedId,
                IsCancelled = false
            };

            _context.Reports.Add(newReport);
            await _context.SaveChangesAsync();

            if (existingReport != null)
            {
                existingReport.CommentsCancelled = $"Replaced by new report #{newReport.Id}";
                await _context.SaveChangesAsync();

                await _signatureService.SignEntityAsync(
                    "reports",
                    existingReport.Id,
                    userId,
                    "Cancellation",
                    clientIp,
                    existingReport.CommentsCancelled,
                    _context);
            }

            var reception = await _context.Receptions
                .Include(r => r.ControlCode)
                .FirstOrDefaultAsync(r => r.Id == reception_id);

            if (reception == null) throw new ArgumentException("Reception not found");

            bool isCertification = reception.TypeId == 1;
            Spec? activeSpec = null;
            if (isCertification && reception.ControlCode?.MaterialId != null)
            {
                activeSpec = await _context.Specs
                    .Include(s => s.SpecTests)
                    .FirstOrDefaultAsync(s => s.MaterialId == reception.ControlCode.MaterialId && s.IsSubmitted && !s.IsCancelled);
            }

            var reportTestData = await GetReportTestDataInternal(reception_id);

            if (reportTestData.Count == 0)
            {
                throw new InvalidOperationException("No reported measurements found for this reception. Cannot create a testing report.");
            }

            foreach (var data in reportTestData)
            {
                var test = data.TestInfo;
                SpecTest? specTest = null;
                if (isCertification && activeSpec != null && test != null)
                {
                    specTest = activeSpec.SpecTests.FirstOrDefault(st => st.TestId == test.Id && st.KeyIdx == data.Idx);
                }

                for (var i = 0; i < data.RawValues.Count; i++)
                {
                    var value = data.RawValues[i];
                    if (value != null)
                    {
                        decimal? uncertaintyValue = null;
                        decimal? coverageFactorK = null;

                        if (isCertification && activeSpec != null && specTest != null && specTest.UseUncertainty && test != null)
                        {
                            var targetTv = test.StructureTypeId == 3 
                                ? test.TestValues?.FirstOrDefault(tv => tv.KeyIdx == data.Idx)
                                : test.TestValues?.FirstOrDefault(tv => tv.KeyIdx == 0);
                            if (targetTv?.RelativeUncertaintyPct.HasValue == true)
                            {
                                uncertaintyValue = (targetTv.RelativeUncertaintyPct.Value * (decimal)value) / 100m;
                            }
                            coverageFactorK = targetTv?.DefaultCoverageFactorK;
                        }

                        _context.ReportTests.Add(new ReportTest
                        {
                            ReportId = newReport.Id,
                            MeasurementId = data.MeasurementId,
                            TestId = data.TestId,
                            Idx = test.StructureTypeId == 2 ? i : data.Idx,
                            Value = (decimal)value,
                            UncertaintyValue = uncertaintyValue,
                            CoverageFactorK = coverageFactorK
                        });
                    }
                }
            }

            var measurements = await _context.Measurements
                .Where(m => m.ReceptionId == reception_id && m.IsReported)
                .ToListAsync();

            foreach (var m in measurements)
            {
                m.IsReadonly = true;
                m.DateReadonly = DateTime.UtcNow;
            }

            await _context.SaveChangesAsync();

            // Refresh change tracker or ensure context has persisted data ready for signing
            await _signatureService.SignEntityAsync(
                "reports",
                newReport.Id,
                userId,
                "Submission",
                clientIp,
                dto.Comments,
                _context);

            await transaction.CommitAsync();

            return new() { Id = newReport.Id };
        }
        catch (Exception ex)
        {
            await transaction.RollbackAsync();
            throw ex;
        }
    }

    // GET /receptions/:reception_id/check_report_conflict
    public async Task<bool> CheckReportConflict(long reception_id)
    {
        var report = await _context.Reports.FirstOrDefaultAsync(r => r.ReceptionId == reception_id && !r.IsCancelled);
        if (report == null) return false;

        var conflict = await _context.CertificateTests
            .Include(ct => ct.Certificate)
            .AnyAsync(ct => ct.ReportId == report.Id && 
                            ct.Certificate.IsSubmitted && 
                            !ct.Certificate.IsCancelled && 
                            ct.Certificate.IsConformingSpec);

        return conflict;
    }

    // GET /receptions/:reception_id/measurement_tests
    public async Task<List<MeasurementTestDetailDto>> GetReceptionMeasurementTests(long reception_id)
    {
        var measurements = await _context.Measurements
            .Where(m => m.ReceptionId == reception_id && !m.FormId.HasValue)
            .ToListAsync();

        var measurementsList = new List<MeasurementTestDetailDto>();
        foreach (var m in measurements)
        {
            var dto = await _measurementsService.GetMeasurementTest(m.Id);
            if (dto != null) measurementsList.Add(dto);
        }

        return measurementsList;
    }

    // GET /receptions/:reception_id/measurement_params
    public async Task<List<MeasurementParamDetailDto>> GetReceptionMeasurementParams(long reception_id)
    {
        var measurements = await _context.Measurements
            .Where(m => m.ReceptionId == reception_id && m.FormId.HasValue)
            .ToListAsync();

        var measurementsList = new List<MeasurementParamDetailDto>();
        foreach (var m in measurements)
        {
            var dto = await GetMeasurementParamData(m.Id);
            if (dto != null) measurementsList.Add(dto);
        }

        return measurementsList;
    }

    public async Task<PreviewReportDto> GetPreviewReport(long receptionId)
    {
        var reception = await _context.Receptions
            .Include(r => r.Type)
            .Include(r => r.ControlCode).ThenInclude(cc => cc.Material)
            .Include(r => r.UserSubmitted)
            .FirstOrDefaultAsync(r => r.Id == receptionId);

        if (reception == null) throw new ArgumentException("Reception not found");

        var isCertification = reception.TypeId == 1;
        var dto = new PreviewReportDto
        {
            ReceptionId = receptionId,
            MaterialName = reception.ControlCode?.Material?.Name ?? reception.MaterialName,
            ControlCodeName = reception.ControlCode?.Code,
            ReceptionTypeName = reception.Type.Name,
            UserSubmittedTag = reception.UserSubmitted?.Tag,
            DateSubmitted = reception.DateSubmitted,
            CommentsSubmitted = reception.CommentsSubmitted,
            IsCertification = isCertification
        };

        var allTests = await _context.Tests
            .Include(t => t.TestValues)
                .ThenInclude(tv => tv.Type)
            .Include(t => t.TestValues)
                .ThenInclude(tv => tv.Unit)
            .ToListAsync();
        
        var measurementTests = await GetReceptionMeasurementTests(receptionId);
        var measurementParams = await GetReceptionMeasurementParams(receptionId);

        var reportTestData = await GetReportTestDataInternal(receptionId);
        var testsList = new List<PreviewTestRowDto>();

        Spec? activeSpec = null;
        if (isCertification && reception.ControlCode?.MaterialId != null)
        {
            activeSpec = await _context.Specs
                .Include(s => s.SpecTests)
                .FirstOrDefaultAsync(s => s.MaterialId == reception.ControlCode.MaterialId && s.IsSubmitted && !s.IsCancelled);
            dto.ActiveSpecId = activeSpec?.Id;
        }

        foreach (var data in reportTestData)
        {
            var test = data.TestInfo!;
            var idx = data.Idx;
            var tv = test.TestValues?.FirstOrDefault(v => v.KeyIdx == idx);
            var tv0 = test.TestValues?.FirstOrDefault(tv => tv.KeyIdx == 0);

            string testName = test.StructureTypeId == 3 ? test.GetFormattedName(idx) : test.Name;
            string typeName = "";
            if (test.StructureTypeId == 2)
            {
                typeName = $"[{tv0?.Type?.Name}]";
            }
            else if (test.StructureTypeId == 3)
            {
                typeName = tv?.Type?.Name ?? "";
            }
            else
            {
                typeName = tv0?.Type?.Name ?? "";
            }

            string? unitName = test.StructureTypeId == 3 ? tv?.Unit?.Name : tv0?.Unit?.Name;

            var row = new PreviewTestRowDto
            {
                MeasurementId = data.MeasurementId,
                HasForm = data.HasForm,
                NrOrd = data.NrOrd,
                TestId = data.TestId,
                Idx = data.Idx,
                TestName = testName,
                TypeName = typeName,
                UnitName = unitName,
                FormattedValues = data.FormattedValues
            };
            
            if (isCertification && activeSpec != null)
            {
                var specTest = activeSpec.SpecTests.FirstOrDefault(st => st.TestId == row.TestId && st.KeyIdx == data.Idx);
                if (specTest != null)
                {
                    row.SpecNote = specTest.ConditionNote;

                    for (var i = 0; i < data.RawValues.Count; i++)
                    {
                        var val = data.RawValues[i];
                        if (val.HasValue)
                        {
                            decimal? uncertaintyValue = null;
                            decimal? coverageFactorK = null;

                            if (specTest.UseUncertainty && test != null)
                            {
                                var targetTv = test.StructureTypeId == 3 ? tv : tv0;
                                if (targetTv?.RelativeUncertaintyPct.HasValue == true)
                                {
                                    uncertaintyValue = (targetTv.RelativeUncertaintyPct.Value * val.Value) / 100m;
                                }
                                coverageFactorK = targetTv?.DefaultCoverageFactorK;
                            }

                            string uncDisplay = "";
                            if (uncertaintyValue.HasValue && coverageFactorK.HasValue)
                            {
                                uncDisplay = $"±{uncertaintyValue.Value.ToString("G29")} (k = {coverageFactorK.Value.ToString("G29")})";
                            }
                            row.UncertaintyValues.Add(uncDisplay);

                            if (!string.IsNullOrEmpty(specTest.Condition))
                            {
                                var evalParams = new Dictionary<string, decimal> { { "value", val.Value } };
                                try
                                {
                                    var result = QCFormula.Formula.EvaluateFormula(specTest.Condition, evalParams);
                                    if (result is bool b) row.ConformingResults.Add(b);
                                    else if (result is decimal d) row.ConformingResults.Add(d != 0);
                                    else row.ConformingResults.Add(null);
                                }
                                catch { row.ConformingResults.Add(false); }

                                if (uncertaintyValue.HasValue && coverageFactorK.HasValue)
                                {
                                    var u = uncertaintyValue.Value * coverageFactorK.Value;
                                    var valMinusU = val.Value - u;
                                    var valPlusU = val.Value + u;
                                    bool confMinus = false;
                                    bool confPlus = false;
                                    try
                                    {
                                        var resMinus = QCFormula.Formula.EvaluateFormula(specTest.Condition, new Dictionary<string, decimal> { { "value", valMinusU } });
                                        if (resMinus is bool bm) confMinus = bm;
                                        else if (resMinus is decimal dm) confMinus = dm != 0;

                                        var resPlus = QCFormula.Formula.EvaluateFormula(specTest.Condition, new Dictionary<string, decimal> { { "value", valPlusU } });
                                        if (resPlus is bool bp) confPlus = bp;
                                        else if (resPlus is decimal dp) confPlus = dp != 0;

                                        row.ConformingUncertaintyResults.Add(confMinus && confPlus);
                                    }
                                    catch
                                    {
                                        row.ConformingUncertaintyResults.Add(false);
                                    }
                                }
                                else
                                {
                                    row.ConformingUncertaintyResults.Add(true);
                                }
                            }
                            else
                            {
                                row.ConformingResults.Add(null);
                                row.ConformingUncertaintyResults.Add(true);
                            }
                        }
                        else
                        {
                            row.UncertaintyValues.Add("");
                            row.ConformingResults.Add(null);
                            row.ConformingUncertaintyResults.Add(null);
                        }
                    }
                }
            }
            testsList.Add(row);
        }

        dto.Tests = testsList
            .OrderBy(t => t.MeasurementId)
            .ThenBy(t => t.NrOrd)
            .ToList();

        return dto;
    }

    private List<decimal?> GetRawValues(MeasurementTestDto t)
    {
        var res = new List<decimal?>();
        if (t.Value is IEnumerable<decimal> enumerable)
        {
            foreach (var v in enumerable) res.Add(v);
        }
        else if (t.Value is decimal d)
        {
            res.Add(d);
        }
        else if (t.Value != null && decimal.TryParse(t.Value.ToString(), out decimal parsed))
        {
            res.Add(parsed);
        }
        return res;
    }

    private List<string> FormatValues(MeasurementTestDto t, Test test, int keyIdx = 0)
    {
        List<string> rawValues = new();
        if (t.Value is IEnumerable<decimal> enumerable)
        {
            foreach (var v in enumerable) rawValues.Add(v.ToString());
        }
        else
        {
            rawValues.Add(t.Value?.ToString() ?? "");
        }

        var tv = test.TestValues?.FirstOrDefault(tv => tv.KeyIdx == keyIdx);
        if (tv?.TypeId == 3) // Boolean
        {
            return rawValues.Select(v => v == "1" || v.ToLower() == "true" ? "Yes" : "No").ToList();
        }
        if (tv?.TypeId == 4 && tv?.Enums != null) // Enum
        {
            return rawValues.Select(v => int.TryParse(v, out int intVal) && intVal >= 1 && intVal <= tv.Enums.Count ? tv.Enums[intVal - 1] : v).ToList();
        }
        
        return rawValues;
    }

    private class InternalReportTestData
    {
        public long MeasurementId { get; set; }
        public long TestId { get; set; }
        public int Idx { get; set; }
        public decimal Value { get; set; }
        public bool HasForm { get; set; }
        public long NrOrd { get; set; }
        
        // Extra info for preview
        public Test? TestInfo { get; set; }
        public List<string> FormattedValues { get; set; } = new();
        public List<decimal?> RawValues { get; set; } = new();
    }

    private async Task<List<InternalReportTestData>> GetReportTestDataInternal(long receptionId)
    {
        var allTests = await _context.Tests
            .Include(t => t.TestValues)
                .ThenInclude(tv => tv.Type)
            .Include(t => t.TestValues)
                .ThenInclude(tv => tv.Unit)
            .ToListAsync();
        
        var measurementTests = await GetReceptionMeasurementTests(receptionId);
        var measurementParams = await GetReceptionMeasurementParams(receptionId);

        var reportedTests = measurementTests.Where(m => m.IsReported).ToList();
        var reportedParams = measurementParams.Where(m => m.IsReported).ToList();

        var result = new List<InternalReportTestData>();

        foreach (var m in reportedTests)
        {
            if (m.Tests != null)
            {
                var testGroups = m.Tests.GroupBy(t => t.TestId);
                foreach (var tGroup in testGroups)
                {
                    var test = allTests.First(x => x.Id == tGroup.Key);
                    if (test.StructureTypeId == 2) // Array
                    {
                        var list = tGroup.Select(t => t.Value is decimal d ? d : (decimal.TryParse(t.Value?.ToString(), out decimal dv) ? dv : (decimal?)null)).Where(v => v.HasValue).Select(v => v!.Value).ToList();
                        var mockT = new MeasurementTestDto { TestId = test.Id, Value = list };
                        var data = new InternalReportTestData
                        {
                            MeasurementId = m.Id,
                            TestId = test.Id,
                            Idx = 0,
                            Value = list.FirstOrDefault(),
                            HasForm = false,
                            NrOrd = test.NrOrd,
                            TestInfo = test,
                            FormattedValues = FormatValues(mockT, test, 0),
                            RawValues = GetRawValues(mockT)
                        };
                        result.Add(data);
                    }
                    else if (test.StructureTypeId == 3) // Dictionary
                    {
                        foreach (var t in tGroup)
                        {
                            decimal val = t.Value is decimal d ? d : (decimal.TryParse(t.Value?.ToString(), out decimal dv) ? dv : 0);
                            var mockT = new MeasurementTestDto { TestId = test.Id, Value = val };
                            var data = new InternalReportTestData
                            {
                                MeasurementId = m.Id,
                                TestId = test.Id,
                                Idx = t.KeyIdx,
                                Value = val,
                                HasForm = false,
                                NrOrd = test.NrOrd,
                                TestInfo = test,
                                FormattedValues = FormatValues(mockT, test, t.KeyIdx),
                                RawValues = new List<decimal?> { val }
                            };
                            result.Add(data);
                        }
                    }
                    else // Scalar
                    {
                        var t = tGroup.First();
                        decimal val = t.Value is decimal d ? d : (decimal.TryParse(t.Value?.ToString(), out decimal dv) ? dv : 0);
                        var mockT = new MeasurementTestDto { TestId = test.Id, Value = val };
                        var data = new InternalReportTestData
                        {
                            MeasurementId = m.Id,
                            TestId = test.Id,
                            Idx = 0,
                            Value = val,
                            HasForm = false,
                            NrOrd = test.NrOrd,
                            TestInfo = test,
                            FormattedValues = FormatValues(mockT, test, 0),
                            RawValues = new List<decimal?> { val }
                        };
                        result.Add(data);
                    }
                }
            }
        }

        foreach (var m in reportedParams)
        {
            var formParamsSchema = await _formsService.GetFormParamValues(m.FormId);

            var measurementParamsRows = await _context.MeasurementParams
                .Where(mp => mp.MeasurementId == m.Id && mp.FormId == m.FormId)
                .ToListAsync();

            var paramGroups = measurementParamsRows.GroupBy(mp => mp.TestId);
            foreach (var pGroup in paramGroups)
            {
                var test = allTests.FirstOrDefault(x => x.Id == pGroup.Key);
                if (test == null || test.IsParam) continue;

                var paramInfo = formParamsSchema.FirstOrDefault(p => p.TestId == test.Id);
                long nrOrd = paramInfo?.NrOrd ?? test.NrOrd;

                if (test.StructureTypeId == 2) // Array
                {
                    if (paramInfo == null || !paramInfo.IsPublic) continue;
                    var sorted = pGroup.OrderBy(mp => mp.Idx).ToList();
                    var decimalList = sorted.Select(mp => (decimal?)mp.Value).Where(v => v.HasValue).Select(v => v!.Value).ToList();
                    var mockT = new MeasurementTestDto { TestId = test.Id, Value = decimalList };
                    var data = new InternalReportTestData
                    {
                        MeasurementId = m.Id,
                        TestId = test.Id,
                        Idx = 0,
                        Value = decimalList.FirstOrDefault(),
                        HasForm = true,
                        NrOrd = nrOrd,
                        TestInfo = test,
                        FormattedValues = FormatValues(mockT, test, 0),
                        RawValues = GetRawValues(mockT)
                    };
                    result.Add(data);
                }
                else if (test.StructureTypeId == 3) // Dictionary
                {
                    foreach (var mp in pGroup)
                    {
                        var dictParamInfo = formParamsSchema.FirstOrDefault(p => p.TestId == test.Id && p.KeyIdx == mp.Idx);
                        if (dictParamInfo == null || !dictParamInfo.IsPublic) continue;
                        decimal val = mp.Value;
                        var mockT = new MeasurementTestDto { TestId = test.Id, Value = val };
                        var data = new InternalReportTestData
                        {
                            MeasurementId = m.Id,
                            TestId = test.Id,
                            Idx = mp.Idx,
                            Value = val,
                            HasForm = true,
                            NrOrd = dictParamInfo.NrOrd,
                            TestInfo = test,
                            FormattedValues = FormatValues(mockT, test, mp.Idx),
                            RawValues = new List<decimal?> { val }
                        };
                        result.Add(data);
                    }
                }
                else // Scalar
                {
                    if (paramInfo == null || !paramInfo.IsPublic) continue;
                    var mp = pGroup.First();
                    decimal val = mp.Value;
                    var mockT = new MeasurementTestDto { TestId = test.Id, Value = val };
                    var data = new InternalReportTestData
                    {
                        MeasurementId = m.Id,
                        TestId = test.Id,
                        Idx = 0,
                        Value = val,
                        HasForm = true,
                        NrOrd = nrOrd,
                        TestInfo = test,
                        FormattedValues = FormatValues(mockT, test, 0),
                        RawValues = new List<decimal?> { val }
                    };
                    result.Add(data);
                }
            }
        }

        return result;
    }

    public async Task<ExpressCertificateResultDto> SubmitExpressCertificate(long reception_id, ExpressCertificateDto dto, long userId, string clientIp = "127.0.0.1")
    {
        var reception = await _context.Receptions
            .Include(r => r.ControlCode)
            .FirstOrDefaultAsync(r => r.Id == reception_id);

        if (reception == null)
        {
            return new ExpressCertificateResultDto { Success = false, ErrorMessage = "Reception not found." };
        }

        if (reception.TypeId != 1 || !reception.ControlCodeId.HasValue)
        {
            return new ExpressCertificateResultDto { Success = false, ErrorMessage = "Express certification is only allowed for certification samples." };
        }

        long controlCodeId = reception.ControlCodeId.Value;
        long materialId = reception.ControlCode!.MaterialId;

        // 1. Check whether a certificate (in any status Draft, Submitted, Canceled) is already present for the current batch (control_code_id) in database table 'certificates'
        var anyCertExists = await _context.Certificates
            .AnyAsync(c => c.ControlCodeId == controlCodeId);

        if (anyCertExists)
        {
            return new ExpressCertificateResultDto
            {
                Success = false,
                ErrorMessage = "A quality certificate (Draft, Submitted, or Canceled) is already present for this batch (control code)."
            };
        }

        // 2. Check whether there is a valid testing report (Submitted but not Canceled) already present in database table 'reports' but on a different sample reception for the same batch
        var validReportOnOtherReceptionExists = await _context.Reports
            .Include(r => r.Reception)
            .AnyAsync(r => r.Reception.ControlCodeId == controlCodeId && r.ReceptionId != reception_id && r.IsSubmitted && !r.IsCancelled);

        if (validReportOnOtherReceptionExists)
        {
            return new ExpressCertificateResultDto
            {
                Success = false,
                ErrorMessage = "A valid testing report already exists on a different sample reception for this batch."
            };
        }

        // 3. If first 2 conditions are met, assess test result conformity in memory without writing any data to DB
        var activeSpec = await _context.Specs
            .Where(s => s.MaterialId == materialId && s.IsSubmitted && !s.IsCancelled)
            .OrderByDescending(s => s.Id)
            .FirstOrDefaultAsync();

        if (activeSpec == null)
        {
            return new ExpressCertificateResultDto
            {
                Success = false,
                ErrorMessage = "No valid active specification found for this material."
            };
        }

        var inFlightReportData = await GetReportTestDataInternal(reception_id);
        if (inFlightReportData.Count == 0)
        {
            return new ExpressCertificateResultDto
            {
                Success = false,
                ErrorMessage = "No reported measurements found for this reception. Cannot create a testing report or certificate."
            };
        }

        var inFlightTestRows = new List<(long MeasurementId, bool HasForm, long TestId, decimal Value, int Idx, decimal? UncertaintyValue, decimal? CoverageFactorK)>();
        foreach (var data in inFlightReportData)
        {
            var test = data.TestInfo;
            var idx = data.Idx;
            var tv = test?.TestValues?.FirstOrDefault(v => v.KeyIdx == idx);
            var tv0 = test?.TestValues?.FirstOrDefault(tv => tv.KeyIdx == 0);

            var specTest = activeSpec.SpecTests.FirstOrDefault(st => st.TestId == data.TestId && st.KeyIdx == idx);
            bool useUncertainty = specTest != null && specTest.UseUncertainty;

            for (var i = 0; i < data.RawValues.Count; i++)
            {
                var val = data.RawValues[i];
                if (val.HasValue)
                {
                    decimal? uncertaintyValue = null;
                    decimal? coverageFactorK = null;

                    if (useUncertainty && test != null)
                    {
                        var targetTv = test.StructureTypeId == 3 ? tv : tv0;
                        if (targetTv?.RelativeUncertaintyPct.HasValue == true)
                        {
                            uncertaintyValue = (targetTv.RelativeUncertaintyPct.Value * val.Value) / 100m;
                        }
                        coverageFactorK = targetTv?.DefaultCoverageFactorK;
                    }

                    inFlightTestRows.Add((data.MeasurementId, data.HasForm, data.TestId, val.Value, test?.StructureTypeId == 2 ? i : idx, uncertaintyValue, coverageFactorK));
                }
            }
        }

        var analysis = await _certificatesService.AnalyzeInFlightResults(activeSpec.Id, controlCodeId, inFlightTestRows);
        if (!analysis.IsConformingSpec)
        {
            return new ExpressCertificateResultDto
            {
                Success = false,
                ErrorMessage = $"Conformity verification failed:\n{analysis.AnalysisResult}"
            };
        }

        // 4. Everything is OK -> submit testing report (reusing CreateReport) and then issue quality certificate (reusing GenerateCertificate and SubmitCertificate)
        var reportIdDto = await CreateReport(reception_id, new CreateReportDto
        {
            Comments = dto.Comments
        }, userId, clientIp);

        var generateDto = new GenerateCertificateDto
        {
            MaterialId = materialId,
            ControlCodeId = controlCodeId
        };

        var certDetail = await _certificatesService.GenerateCertificate(generateDto, userId);
        if (certDetail == null)
        {
            return new ExpressCertificateResultDto
            {
                Success = false,
                ErrorMessage = "Failed to generate quality certificate."
            };
        }

        await _certificatesService.SubmitCertificate(certDetail.Id, new CertificateActionDto
        {
            CommentsSubmitted = dto.Comments
        }, userId, clientIp);

        return new ExpressCertificateResultDto
        {
            Success = true,
            CertificateId = certDetail.Id
        };
    }

    public async Task<List<ReceptionTypeDto>> GetAllReceptionTypes()
    {
        var receptionTypes = await _context.ReceptionTypes
            .Select(rt => new ReceptionTypeDto
            {
                Id = rt.Id,
                Name = rt.Name
            })
            .ToListAsync();

        return receptionTypes;
    }
}
