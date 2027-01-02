using Microsoft.EntityFrameworkCore;
using QCLab.Client.Dtos;
using QCLab.Client.Services.Interfaces;
using QCLab.Models;

namespace QCLab.Services;

public class TestsService : ITestsService
{
    private readonly QualityControlContext _context;

    public TestsService(QualityControlContext context)
    {
        _context = context;
    }

    private static TestDto MapTestToDto(Test test)
    {
        return new TestDto
        {
            Id = test.Id,
            Name = test.Name,
            Code = test.Code,
            Description = test.Description,
            StructureTypeId = test.StructureTypeId,
            StructureTypeName = test.StructureType?.Name ?? string.Empty,
            IsParam = test.IsParam,
            ForEnvironmentalControl = test.ForEnvironmentalControl,
            ForCertification = test.ForCertification,
            ForCertifiedReference = test.ForCertifiedReference,
            NormId = test.NormId,
            NormRef = test.NormRef,
            SopId = test.SopId,
            IsFormValidated = test.IsFormValidated,
            DateFormValidated = test.DateFormValidated,
            NrOrd = test.NrOrd,
            IsObsolete = test.IsObsolete,
            DateCreated = test.DateCreated,
            DateObsolete = test.DateObsolete,
            CommentsObsolete = test.CommentsObsolete,
            TestValues = test.TestValues?.OrderBy(tv => tv.KeyIdx).Select(tv => new TestValueDto
            {
                KeyIdx = tv.KeyIdx,
                Key = tv.Key ?? string.Empty,
                Note = tv.Note,
                TypeId = tv.TypeId,
                TypeName = tv.Type?.Name ?? string.Empty,
                Enums = tv.TypeId == 4 ? (tv.Enums ?? new List<string>()) : null,
                UnitId = tv.UnitId,
                UnitName = tv.Unit?.Name,
                RelativeUncertaintyPct = tv.RelativeUncertaintyPct,
                DefaultCoverageFactorK = tv.DefaultCoverageFactorK
            }).ToList() ?? new()
        };
    }

    // GET /tests
    public async Task<List<TestDto>> GetAllTests()
    {
        var tests = await _context.Tests
            .Include(t => t.TestValues)
                .ThenInclude(tv => tv.Type)
            .Include(t => t.TestValues)
                .ThenInclude(tv => tv.Unit)
            .Include(t => t.StructureType)
            .ToListAsync();

        return tests.Select(MapTestToDto).ToList();
    }

    public async Task<List<long>> GetCertifiedTestIds()
    {
        return await _context.Tests
            .Where(t => t.ForCertification && !t.IsObsolete)
            .Select(t => t.Id)
            .ToListAsync();
    }

    public async Task<List<TestDto>> GetCertifiedReferenceTests()
    {
        var tests = await _context.Tests
            .Include(t => t.TestValues)
                .ThenInclude(tv => tv.Type)
            .Include(t => t.TestValues)
                .ThenInclude(tv => tv.Unit)
            .Include(t => t.StructureType)
            .Where(t => t.ForCertifiedReference && !t.IsObsolete)
            .OrderBy(t => t.Name)
            .ToListAsync();

        return tests.Select(MapTestToDto).ToList();
    }

    public async Task<List<CertifiedReferenceValueDto>> GetCertifiedReferenceValues(long testId, int[]? requiredIndices = null)
    {
        var test = await _context.Tests
            .Include(t => t.TestValues)
            .FirstOrDefaultAsync(t => t.Id == testId);

        if (test == null || !test.ForCertifiedReference)
        {
            return new List<CertifiedReferenceValueDto>();
        }

        var requiredSet = new HashSet<int>();
        if (test.StructureTypeId == 3) // Dictionary
        {
            if (requiredIndices != null && requiredIndices.Length > 0)
            {
                foreach (var idx in requiredIndices)
                {
                    requiredSet.Add(idx);
                }
            }
            else
            {
                foreach (var tv in test.TestValues)
                {
                    requiredSet.Add(tv.KeyIdx);
                }
            }
        }
        else
        {
            requiredSet.Add(0);
        }

        if (requiredSet.Count == 0)
        {
            return new List<CertifiedReferenceValueDto>();
        }

        // Only materials marked as reagent & certified reference with all required (test_id, key_idx) entries in material_tests
        var eligibleMaterialIds = await _context.Materials
            .Where(m =>
                m.IsReagent &&
                m.IsCertifiedReference &&
                m.MaterialTests
                    .Where(mt => mt.TestId == testId && requiredSet.Contains(mt.KeyIdx))
                    .Select(mt => mt.KeyIdx)
                    .Distinct()
                    .Count() == requiredSet.Count)
            .Select(m => m.Id)
            .ToListAsync();

        if (eligibleMaterialIds.Count == 0)
        {
            return new List<CertifiedReferenceValueDto>();
        }

        var today = DateOnly.FromDateTime(DateTime.Today);
        var result = new List<CertifiedReferenceValueDto>();

        // 1. From reagent_supplier_lot_test_values (Source = "Supplier")
        var supplierLotTestValues = await _context.ReagentSupplierLotTestValues
            .Include(rs => rs.ReagentSupplierLotCertTest)
                .ThenInclude(ct => ct.ControlCode)
                    .ThenInclude(sl => sl.ControlCode)
                        .ThenInclude(rl => rl.ControlCode)
                            .ThenInclude(cc => cc.Material)
            .Where(rs =>
                rs.TestId == testId &&
                eligibleMaterialIds.Contains(rs.ReagentSupplierLotCertTest.ControlCode.ControlCode.ControlCode.MaterialId) &&
                rs.ReagentSupplierLotCertTest.ControlCode.ControlCode.StatusId == 2 &&
                rs.ReagentSupplierLotCertTest.ControlCode.ControlCode.ExpirationDate >= today)
            .ToListAsync();

        foreach (var group in supplierLotTestValues.GroupBy(rs => rs.ControlCodeId))
        {
            var valuesMap = group
                .GroupBy(v => v.Idx)
                .ToDictionary(g => g.Key, g => g.First().Value);

            if (!requiredSet.All(idx => valuesMap.ContainsKey(idx)))
            {
                continue;
            }

            var first = group.First();
            var reagentLot = first.ReagentSupplierLotCertTest.ControlCode.ControlCode;
            var controlCode = reagentLot.ControlCode;
            var primaryIdx = valuesMap.ContainsKey(0) ? 0 : requiredSet.OrderBy(i => i).First();

            result.Add(new CertifiedReferenceValueDto
            {
                MaterialName = controlCode.Material.Name,
                LotCode = controlCode.Code,
                Source = "Supplier",
                ExpirationDate = reagentLot.ExpirationDate,
                Value = valuesMap[primaryIdx],
                Values = valuesMap,
                CertificateId = null,
                ControlCodeId = first.ControlCodeId,
                TestId = testId
            });
        }

        // 2. From certificate_tests (Source = "Cert")
        var certTests = await _context.CertificateTests
            .Include(ct => ct.Certificate)
                .ThenInclude(c => c.ControlCode)
                    .ThenInclude(cc => cc.Material)
            .Include(ct => ct.Certificate)
                .ThenInclude(c => c.ControlCode)
                    .ThenInclude(cc => cc.ReagentLot)
            .Where(ct =>
                ct.TestId == testId &&
                !ct.Certificate.IsCancelled &&
                eligibleMaterialIds.Contains(ct.Certificate.ControlCode.MaterialId) &&
                ct.Certificate.ControlCode.ReagentLot != null &&
                ct.Certificate.ControlCode.ReagentLot.StatusId == 2 &&
                ct.Certificate.ControlCode.ReagentLot.ExpirationDate >= today)
            .ToListAsync();

        foreach (var group in certTests.GroupBy(ct => ct.CertificateId))
        {
            var valuesMap = group
                .GroupBy(v => v.Idx)
                .ToDictionary(g => g.Key, g => g.OrderByDescending(x => x.ReportId).First().Value);

            if (!requiredSet.All(idx => valuesMap.ContainsKey(idx)))
            {
                continue;
            }

            var first = group.First();
            var controlCode = first.Certificate.ControlCode;
            var reagentLot = controlCode.ReagentLot!;
            var primaryIdx = valuesMap.ContainsKey(0) ? 0 : requiredSet.OrderBy(i => i).First();

            result.Add(new CertifiedReferenceValueDto
            {
                MaterialName = controlCode.Material.Name,
                LotCode = controlCode.Code,
                Source = "Cert",
                ExpirationDate = reagentLot.ExpirationDate,
                Value = valuesMap[primaryIdx],
                Values = valuesMap,
                CertificateId = first.CertificateId,
                ControlCodeId = null,
                TestId = testId
            });
        }

        return result
            .OrderBy(r => r.MaterialName)
            .ThenBy(r => r.LotCode)
            .ToList();
    }

    // GET /tests/check_code_uniqueness
    public async Task<bool> CheckCodeUniqueness(string code, long? id)
    {
        var query = _context.Tests.AsQueryable();
        query = query.Where(t => t.Code == code);
        
        if (id.HasValue)
        {
            query = query.Where(t => t.Id != id.Value);
        }

        var count = await query.CountAsync();
        return count == 0;
    }

    // GET /tests/{id}
    public async Task<TestDto?> GetTest(long id)
    {
        var test = await _context.Tests
            .Include(t => t.TestValues)
                .ThenInclude(tv => tv.Type)
            .Include(t => t.TestValues)
                .ThenInclude(tv => tv.Unit)
            .Include(t => t.StructureType)
            .FirstOrDefaultAsync(t => t.Id == id);

        if (test == null) return null;

        return MapTestToDto(test);
    }

    // POST /tests
    public async Task<IdDto> CreateTest(CreateTestDto newTest)
    {
        var isParam = newTest.ForEnvironmentalControl ? true : newTest.IsParam;
        var structureTypeId = newTest.StructureTypeId > 0 ? newTest.StructureTypeId : 1;

        var test = new Test
        {
            Name = newTest.Name,
            Code = newTest.Code,
            Description = newTest.Description,
            StructureTypeId = structureTypeId,
            IsParam = isParam,
            ForEnvironmentalControl = newTest.ForEnvironmentalControl,
            ForCertification = isParam ? false : newTest.ForCertification,
            ForCertifiedReference = (structureTypeId != 1 && structureTypeId != 3 || isParam || newTest.ForEnvironmentalControl) ? false : newTest.ForCertifiedReference,
            NormId = newTest.NormId,
            NormRef = newTest.NormRef,
            SopId = newTest.SopId,
            NrOrd = newTest.NrOrd,
            IsObsolete = newTest.IsObsolete,
            DateCreated = DateTime.UtcNow
        };

        if (newTest.TestValues != null && newTest.TestValues.Count > 0)
        {
            int keyIdx = 0;
            foreach (var tvDto in newTest.TestValues)
            {
                List<string>? tvEnums = null;
                if (tvDto.TypeId == 4)
                {
                    tvEnums = new();
                    if (tvDto.Enums != null && tvDto.Enums.Count > 0)
                    {
                        tvEnums = tvDto.Enums.Select(e => e.Trim()).Where(e => !string.IsNullOrEmpty(e)).Distinct().ToList();
                    }
                    else if (!string.IsNullOrEmpty(tvDto.EnumListString))
                    {
                        tvEnums = tvDto.EnumListString
                            .Split(new[] { '\n', '\r', ',', ';' }, StringSplitOptions.RemoveEmptyEntries)
                            .Select(s => s.Trim())
                            .Where(s => !string.IsNullOrEmpty(s))
                            .Distinct()
                            .ToList();
                    }
                }

                test.TestValues.Add(new TestValue
                {
                    KeyIdx = keyIdx++,
                    Key = structureTypeId == 3 ? (tvDto.Key ?? string.Empty) : string.Empty,
                    Note = structureTypeId == 3 ? tvDto.Note : null,
                    TypeId = tvDto.TypeId,
                    Enums = tvEnums,
                    UnitId = tvDto.UnitId,
                    RelativeUncertaintyPct = (!isParam && newTest.ForCertification) ? tvDto.RelativeUncertaintyPct : null,
                    DefaultCoverageFactorK = (!isParam && newTest.ForCertification) ? tvDto.DefaultCoverageFactorK : null
                });
            }
        }

        _context.Tests.Add(test);
        await _context.SaveChangesAsync();

        return new() { Id = test.Id };
    }

    // PUT /tests/reorder
    public async Task ReorderTests(List<ReorderTestDto> testsData)
    {
        using var transaction = await _context.Database.BeginTransactionAsync();
        try
        {
            foreach (var item in testsData)
            {
                var test = await _context.Tests.FindAsync(item.Id);
                if (test != null)
                {
                    test.NrOrd = item.NrOrd;
                }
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

    // PUT /tests/{id}
    public async Task UpdateTest(long id, UpdateTestDto testData)
    {
        using var transaction = await _context.Database.BeginTransactionAsync();
        try
        {
            var test = await _context.Tests.Include(t => t.TestValues).FirstOrDefaultAsync(t => t.Id == id);
            if (test == null) throw new ArgumentException("Test not found");

            var isParam = testData.ForEnvironmentalControl ? true : testData.IsParam;
            var structureTypeId = testData.StructureTypeId > 0 ? testData.StructureTypeId : 1;

            test.Name = testData.Name;
            test.Code = testData.Code;
            test.Description = testData.Description;
            test.StructureTypeId = structureTypeId;
            test.IsParam = isParam;
            test.ForEnvironmentalControl = testData.ForEnvironmentalControl;
            test.ForCertification = isParam ? false : testData.ForCertification;
            test.ForCertifiedReference = (structureTypeId != 1 && structureTypeId != 3 || isParam || testData.ForEnvironmentalControl) ? false : testData.ForCertifiedReference;
            test.NormId = testData.NormId;
            test.NormRef = testData.NormRef;
            test.SopId = testData.SopId;
            test.NrOrd = testData.NrOrd;
            test.IsObsolete = testData.IsObsolete;

            test.TestValues.Clear();

            if (testData.TestValues != null && testData.TestValues.Count > 0)
            {
                int keyIdx = 0;
                foreach (var tvDto in testData.TestValues)
                {
                    List<string>? tvEnums = null;
                    if (tvDto.TypeId == 4)
                    {
                        tvEnums = new();
                        if (tvDto.Enums != null && tvDto.Enums.Count > 0)
                        {
                            tvEnums = tvDto.Enums.Select(e => e.Trim()).Where(e => !string.IsNullOrEmpty(e)).Distinct().ToList();
                        }
                        else if (!string.IsNullOrEmpty(tvDto.EnumListString))
                        {
                            tvEnums = tvDto.EnumListString
                                .Split(new[] { '\n', '\r', ',', ';' }, StringSplitOptions.RemoveEmptyEntries)
                                .Select(s => s.Trim())
                                .Where(s => !string.IsNullOrEmpty(s))
                                .Distinct()
                                .ToList();
                        }
                    }

                    test.TestValues.Add(new TestValue
                    {
                        TestId = test.Id,
                        KeyIdx = keyIdx++,
                        Key = structureTypeId == 3 ? (tvDto.Key ?? string.Empty) : string.Empty,
                        Note = structureTypeId == 3 ? tvDto.Note : null,
                        TypeId = tvDto.TypeId,
                        Enums = tvEnums,
                        UnitId = tvDto.UnitId,
                        RelativeUncertaintyPct = (!isParam && testData.ForCertification) ? tvDto.RelativeUncertaintyPct : null,
                        DefaultCoverageFactorK = (!isParam && testData.ForCertification) ? tvDto.DefaultCoverageFactorK : null
                    });
                }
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

    public async Task ToggleObsolete(long id, ToggleObsoleteDto dto)
    {
        var test = await _context.Tests.FindAsync(id);
        if (test == null) throw new ArgumentException("Test not found");

        test.IsObsolete = dto.IsObsolete;
        test.DateObsolete = dto.IsObsolete ? DateTime.UtcNow : null;
        test.CommentsObsolete = dto.IsObsolete ? dto.Comments : null;
        await _context.SaveChangesAsync();
    }

    public async Task<List<TestEquipmentDto>> GetTestEquipments(long id)
    {
        var equipments = await _context.Tests
            .Where(t => t.Id == id)
            .SelectMany(t => t.Equipment)
            .Select(e => new TestEquipmentDto
            {
                Id = e.Id,
                EquipmentCode = e.EquipmentCode,
                Name = e.Name,
                SerialNumber = e.SerialNumber,
                Status = e.Status != null ? e.Status.Name : string.Empty
            })
            .ToListAsync();

        return equipments;
    }

    public async Task UpdateTestEquipments(long id, UpdateTestEquipmentsDto dto)
    {
        var test = await _context.Tests.Include(t => t.Equipment).FirstOrDefaultAsync(t => t.Id == id);
        if (test == null) throw new ArgumentException("Test not found");

        test.Equipment.Clear();

        if (dto.EquipmentIds != null && dto.EquipmentIds.Count > 0)
        {
            var equipments = await _context.Equipments.Where(e => dto.EquipmentIds.Contains(e.Id)).ToListAsync();
            foreach (var eq in equipments) test.Equipment.Add(eq);
        }

        await _context.SaveChangesAsync();
    }

    public async Task<List<TestReagentDto>> GetTestReagents(long id)
    {
        var reagents = await _context.Tests
            .Where(t => t.Id == id)
            .SelectMany(t => t.Materials)
            .Select(m => new TestReagentDto
            {
                Id = m.Id,
                Code = m.Code,
                Name = m.Name,
                CasNumber = m.CasNumber
            })
            .ToListAsync();

        return reagents;
    }

    public async Task UpdateTestReagents(long id, UpdateTestReagentsDto dto)
    {
        var test = await _context.Tests.Include(t => t.Materials).FirstOrDefaultAsync(t => t.Id == id);
        if (test == null) throw new ArgumentException("Test not found");

        test.Materials.Clear();

        if (dto.MaterialIds != null && dto.MaterialIds.Count > 0)
        {
            var materials = await _context.Materials.Where(m => dto.MaterialIds.Contains(m.Id)).ToListAsync();
            foreach (var mat in materials) test.Materials.Add(mat);
        }

        await _context.SaveChangesAsync();
    }

    public async Task<List<ValueTypeDto>> GetAllValueTypes()
    {
        var valueTypes = await _context.ValueTypes
            .Select(vt => new ValueTypeDto
            {
                Id = vt.Id,
                Name = vt.Name
            })
            .ToListAsync();

        return valueTypes;
    }

    public async Task<List<TestStructureTypeDto>> GetAllTestStructureTypes()
    {
        var structureTypes = await _context.TestStructureTypes
            .Select(st => new TestStructureTypeDto
            {
                Id = st.Id,
                Name = st.Name
            })
            .ToListAsync();

        return structureTypes;
    }
}
