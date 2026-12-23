using Microsoft.EntityFrameworkCore;
using QCLab.Client.Dtos;
using QCLab.Client.Services.Interfaces;
using QCLab.Models;

namespace QCLab.Services;

public class ReagentsService : IReagentsService
{
    private readonly QualityControlContext _context;

    public ReagentsService(QualityControlContext context)
    {
        _context = context;
    }

    // GET /reagents
    public async Task<List<ReagentDto>> GetAllReagents()
    {
        var reagents = await _context.Materials
            .Include(m => m.Norm)
            .Where(m => m.IsReagent)
            .OrderBy(m => m.Name)
            .Select(m => new ReagentDto
            {
                Id = m.Id,
                Name = m.Name,
                Code = m.Code,
                Description = m.Description,
                NormId = m.NormId,
                NormName = m.Norm != null ? m.Norm.Name : null,
                IsCertifiedReference = m.IsCertifiedReference,
                CasNumber = m.CasNumber,
                IsObsolete = m.IsObsolete,
                DateCreated = m.DateCreated,
                DateObsolete = m.DateObsolete,
                CommentsObsolete = m.CommentsObsolete
            })
            .ToListAsync();

        return reagents;
    }

    // GET /reagents/{id}
    public async Task<ReagentDto?> GetReagent(long id)
    {
        var reagent = await _context.Materials
            .Include(m => m.Norm)
            .Where(m => m.Id == id && m.IsReagent)
            .Select(m => new ReagentDto
            {
                Id = m.Id,
                Name = m.Name,
                Code = m.Code,
                Description = m.Description,
                NormId = m.NormId,
                NormName = m.Norm != null ? m.Norm.Name : null,
                IsCertifiedReference = m.IsCertifiedReference,
                CasNumber = m.CasNumber,
                IsObsolete = m.IsObsolete,
                DateCreated = m.DateCreated,
                DateObsolete = m.DateObsolete,
                CommentsObsolete = m.CommentsObsolete
            })
            .FirstOrDefaultAsync();

        return reagent;
    }

    // POST /reagents
    public async Task<IdDto> CreateReagent(CreateReagentDto dto)
    {
        var material = new Material
        {
            Name = dto.Name,
            Code = dto.Code,
            Description = dto.Description,
            NormId = dto.NormId,
            IsProduct = false,
            IsRawMaterial = false,
            IsReagent = true,
            IsCertifiedReference = dto.IsCertifiedReference,
            CasNumber = dto.CasNumber,
            IsObsolete = dto.IsObsolete,
            DateCreated = DateTime.UtcNow
        };

        _context.Materials.Add(material);
        await _context.SaveChangesAsync();

        return new IdDto { Id = material.Id };
    }

    // PUT /reagents/{id}
    public async Task UpdateReagent(long id, UpdateReagentDto dto)
    {
        var material = await _context.Materials.FirstOrDefaultAsync(m => m.Id == id && m.IsReagent);
        if (material == null)
        {
            throw new ArgumentException($"Reagent with id {id} not found.");
        }

        material.Name = dto.Name;
        material.Code = dto.Code;
        material.Description = dto.Description;
        material.CasNumber = dto.CasNumber;
        material.NormId = dto.NormId;
        material.IsObsolete = dto.IsObsolete;
        material.IsCertifiedReference = dto.IsCertifiedReference;

        await _context.SaveChangesAsync();
    }

    // PUT /reagents/{id}/toggle_obsolete
    public async Task ToggleObsolete(long id, ToggleObsoleteDto dto)
    {
        var material = await _context.Materials.FirstOrDefaultAsync(m => m.Id == id && m.IsReagent);
        if (material == null)
        {
            throw new ArgumentException($"Reagent with id {id} not found.");
        }

        material.IsObsolete = dto.IsObsolete;
        if (dto.IsObsolete)
        {
            material.DateObsolete = DateTime.UtcNow;
            material.CommentsObsolete = dto.Comments;
        }
        else
        {
            material.DateObsolete = null;
            material.CommentsObsolete = null;
        }

        await _context.SaveChangesAsync();
    }

    // GET /reagents/statuses
    public async Task<List<ReagentLotStatusDto>> GetReagentLotStatuses()
    {
        return await _context.ReagentLotStatuses
            .OrderBy(s => s.Id)
            .Select(s => new ReagentLotStatusDto
            {
                Id = s.Id,
                Name = s.Name
            })
            .ToListAsync();
    }

    // GET /reagent_suppliers
    public async Task<List<ReagentSupplierDto>> GetAllSuppliers()
    {
        return await _context.ReagentSuppliers
            .OrderBy(s => s.Name)
            .Select(s => new ReagentSupplierDto
            {
                Id = s.Id,
                Name = s.Name
            })
            .ToListAsync();
    }

    // POST /reagent_suppliers
    public async Task<IdDto> CreateSupplier(CreateReagentSupplierDto dto)
    {
        var supplier = new ReagentSupplier
        {
            Name = dto.Name
        };

        _context.ReagentSuppliers.Add(supplier);
        await _context.SaveChangesAsync();

        return new IdDto { Id = supplier.Id };
    }

    // GET /reagents/{reagentId}/lots
    public async Task<List<ReagentLotDto>> GetReagentLots(long reagentId)
    {
        var lots = await _context.ReagentLots
            .Include(rl => rl.ControlCode).ThenInclude(cc => cc.Material)
            .Include(rl => rl.Status)
            .Include(rl => rl.Unit)
            .Include(rl => rl.ProducedByUser)
            .Include(rl => rl.ReagentSupplierLot).ThenInclude(sl => sl.Supplier)
            .Include(rl => rl.IngredientControlCodes).ThenInclude(ing => ing.ControlCode).ThenInclude(cc => cc.Material)
            .Where(rl => rl.ControlCode.MaterialId == reagentId)
            .OrderByDescending(rl => rl.ControlCodeId)
            .ToListAsync();

        return lots.Select(MapToLotDto).ToList();
    }

    // GET /reagent_lots/active
    public async Task<List<ReagentLotDto>> GetAllActiveReagentLots()
    {
        var lots = await _context.ReagentLots
            .Include(rl => rl.ControlCode).ThenInclude(cc => cc.Material)
            .Include(rl => rl.Status)
            .Include(rl => rl.Unit)
            .Include(rl => rl.ProducedByUser)
            .Include(rl => rl.ReagentSupplierLot).ThenInclude(sl => sl.Supplier)
            .Include(rl => rl.IngredientControlCodes).ThenInclude(ing => ing.ControlCode).ThenInclude(cc => cc.Material)
            .Where(rl => rl.StatusId == 2) // Active
            .OrderByDescending(rl => rl.ControlCodeId)
            .ToListAsync();

        return lots.Select(MapToLotDto).ToList();
    }

    // GET /reagent_lots/{controlCodeId}
    public async Task<ReagentLotDto?> GetReagentLot(long controlCodeId)
    {
        var lot = await _context.ReagentLots
            .Include(rl => rl.ControlCode).ThenInclude(cc => cc.Material)
            .Include(rl => rl.Status)
            .Include(rl => rl.Unit)
            .Include(rl => rl.ProducedByUser)
            .Include(rl => rl.ReagentSupplierLot).ThenInclude(sl => sl.Supplier)
            .Include(rl => rl.IngredientControlCodes).ThenInclude(ing => ing.ControlCode).ThenInclude(cc => cc.Material)
            .FirstOrDefaultAsync(rl => rl.ControlCodeId == controlCodeId);

        return lot != null ? MapToLotDto(lot) : null;
    }

    // POST /reagents/supplier_lots
    public async Task<IdDto> CreateSupplierLot(CreateSupplierLotDto dto)
    {
        var cc = new ControlCode
        {
            MaterialId = dto.MaterialId,
            Code = dto.ControlCode,
            IsReceptionReceived = false,
            DateCreated = DateTime.UtcNow
        };
        _context.ControlCodes.Add(cc);
        await _context.SaveChangesAsync();

        var lot = new ReagentLot
        {
            ControlCodeId = cc.Id,
            IsProduced = false,
            StatusId = dto.StatusId,
            UnitId = dto.UnitId,
            Quantity = dto.Quantity,
            ExpirationDate = dto.ExpirationDate
        };
        _context.ReagentLots.Add(lot);

        var supplierLot = new ReagentSupplierLot
        {
            ControlCodeId = cc.Id,
            SupplierId = dto.SupplierId,
            CatalogNumber = dto.CatalogNumber,
            ManufacturerLotNumber = dto.ManufacturerLotNumber,
            CertificateOfAnalysisRef = dto.CertificateOfAnalysisRef,
            Comments = dto.Comments
        };
        _context.ReagentSupplierLots.Add(supplierLot);

        await _context.SaveChangesAsync();
        return new IdDto { Id = cc.Id };
    }

    // PUT /reagents/supplier_lots/{controlCodeId}
    public async Task UpdateSupplierLot(long controlCodeId, UpdateSupplierLotDto dto)
    {
        var lot = await _context.ReagentLots
            .Include(rl => rl.ReagentSupplierLot)
            .FirstOrDefaultAsync(rl => rl.ControlCodeId == controlCodeId);

        if (lot == null || lot.IsProduced)
        {
            throw new ArgumentException($"Supplier lot with controlCodeId {controlCodeId} not found.");
        }

        lot.StatusId = dto.StatusId;
        lot.UnitId = dto.UnitId;
        lot.Quantity = dto.Quantity;
        lot.ExpirationDate = dto.ExpirationDate;

        if (lot.ReagentSupplierLot != null)
        {
            lot.ReagentSupplierLot.SupplierId = dto.SupplierId;
            lot.ReagentSupplierLot.CatalogNumber = dto.CatalogNumber;
            lot.ReagentSupplierLot.ManufacturerLotNumber = dto.ManufacturerLotNumber;
            lot.ReagentSupplierLot.CertificateOfAnalysisRef = dto.CertificateOfAnalysisRef;
            lot.ReagentSupplierLot.Comments = dto.Comments;
        }

        await _context.SaveChangesAsync();
    }

    // POST /reagents/production_lots
    public async Task<IdDto> CreateProductionLot(CreateProductionLotDto dto)
    {
        var cc = new ControlCode
        {
            MaterialId = dto.MaterialId,
            Code = dto.ControlCode,
            IsReceptionReceived = false,
            DateCreated = DateTime.UtcNow
        };
        _context.ControlCodes.Add(cc);
        await _context.SaveChangesAsync();

        var lot = new ReagentLot
        {
            ControlCodeId = cc.Id,
            IsProduced = true,
            ProducedByUserId = dto.ProducedByUserId,
            StatusId = dto.StatusId,
            UnitId = dto.UnitId,
            Quantity = dto.Quantity,
            ExpirationDate = dto.ExpirationDate
        };

        if (dto.IngredientControlCodeIds.Count > 0)
        {
            var ingredients = await _context.ReagentLots
                .Where(r => dto.IngredientControlCodeIds.Contains(r.ControlCodeId))
                .ToListAsync();

            foreach (var ing in ingredients)
            {
                lot.IngredientControlCodes.Add(ing);
            }
        }

        _context.ReagentLots.Add(lot);
        await _context.SaveChangesAsync();

        return new IdDto { Id = cc.Id };
    }

    // PUT /reagents/production_lots/{controlCodeId}
    public async Task UpdateProductionLot(long controlCodeId, UpdateProductionLotDto dto)
    {
        var lot = await _context.ReagentLots
            .Include(rl => rl.IngredientControlCodes)
            .FirstOrDefaultAsync(rl => rl.ControlCodeId == controlCodeId);

        if (lot == null || !lot.IsProduced)
        {
            throw new ArgumentException($"Production lot with controlCodeId {controlCodeId} not found.");
        }

        lot.StatusId = dto.StatusId;
        lot.UnitId = dto.UnitId;
        lot.Quantity = dto.Quantity;
        lot.ExpirationDate = dto.ExpirationDate;
        lot.ProducedByUserId = dto.ProducedByUserId;

        lot.IngredientControlCodes.Clear();
        if (dto.IngredientControlCodeIds.Count > 0)
        {
            var ingredients = await _context.ReagentLots
                .Where(r => dto.IngredientControlCodeIds.Contains(r.ControlCodeId))
                .ToListAsync();

            foreach (var ing in ingredients)
            {
                lot.IngredientControlCodes.Add(ing);
            }
        }

        await _context.SaveChangesAsync();
    }

    private static ReagentLotDto MapToLotDto(ReagentLot rl)
    {
        return new ReagentLotDto
        {
            ControlCodeId = rl.ControlCodeId,
            MaterialId = rl.ControlCode.MaterialId,
            MaterialName = rl.ControlCode.Material != null ? rl.ControlCode.Material.Name : string.Empty,
            ControlCode = rl.ControlCode.Code,
            IsProduced = rl.IsProduced,
            ProducedByUserId = rl.ProducedByUserId,
            ProducedByUserTag = rl.ProducedByUser != null ? rl.ProducedByUser.Tag : null,
            StatusId = rl.StatusId,
            StatusName = rl.Status != null ? rl.Status.Name : string.Empty,
            UnitId = rl.UnitId,
            UnitName = rl.Unit != null ? rl.Unit.Name : null,
            Quantity = rl.Quantity,
            ExpirationDate = rl.ExpirationDate,
            DateCreated = rl.ControlCode.DateCreated,

            SupplierId = rl.ReagentSupplierLot?.SupplierId,
            SupplierName = rl.ReagentSupplierLot?.Supplier != null ? rl.ReagentSupplierLot.Supplier.Name : null,
            CatalogNumber = rl.ReagentSupplierLot?.CatalogNumber,
            ManufacturerLotNumber = rl.ReagentSupplierLot?.ManufacturerLotNumber ?? string.Empty,
            CertificateOfAnalysisRef = rl.ReagentSupplierLot?.CertificateOfAnalysisRef,
            Comments = rl.ReagentSupplierLot?.Comments,
            IsReadonly = rl.ReagentSupplierLot != null && rl.ReagentSupplierLot.IsReadonly,
            DateReadonly = rl.ReagentSupplierLot?.DateReadonly,
            IsCertifiedReference = rl.ControlCode.Material != null && rl.ControlCode.Material.IsCertifiedReference,

            IngredientControlCodeIds = rl.IngredientControlCodes.Select(i => i.ControlCodeId).ToList(),
            IngredientControlCodes = rl.IngredientControlCodes.Select(i => i.ControlCode.Code).ToList(),
            IngredientMaterialCodes = rl.IngredientControlCodes.Select(i => i.ControlCode.Material != null ? i.ControlCode.Material.Name : string.Empty).ToList()
        };
    }

    public async Task<ReagentSupplierLotCertTestDto?> GetSupplierLotCertTest(long controlCodeId)
    {
        var ct = await _context.ReagentSupplierLotCertTests
            .Include(ct => ct.ReagentSupplierLotTestValues)
            .Include(ct => ct.Test)
                .ThenInclude(t => t.TestValues)
                    .ThenInclude(tv => tv.Unit)
            .FirstOrDefaultAsync(ct => ct.ControlCodeId == controlCodeId);

        if (ct == null) return null;

        var tv0 = ct.Test?.TestValues?.FirstOrDefault(tv => tv.KeyIdx == 0);
        var values = ct.ReagentSupplierLotTestValues
            .OrderBy(v => v.Idx)
            .Select(v =>
            {
                var tv = ct.Test?.TestValues?.FirstOrDefault(t => t.KeyIdx == v.Idx);
                return new ReagentSupplierLotTestValueDto
                {
                    Idx = v.Idx,
                    Key = tv?.Key,
                    Note = tv?.Note,
                    TypeId = tv?.TypeId ?? 0,
                    UnitName = tv?.Unit?.Name,
                    Value = v.Value,
                    UncertaintyValue = v.UncertaintyValue,
                    CoverageFactorK = v.CoverageFactorK
                };
            })
            .ToList();

        return new ReagentSupplierLotCertTestDto
        {
            ControlCodeId = ct.ControlCodeId,
            TestId = ct.TestId,
            TestName = ct.Test!.Name,
            TestCode = ct.Test.Code,
            StructureTypeId = ct.Test.StructureTypeId,
            UnitName = tv0?.Unit != null ? tv0.Unit.Name : null,
            TraceabilityStatement = ct.TraceabilityStatement,
            Values = values
        };
    }

    public async Task UpsertSupplierLotCertTest(long controlCodeId, UpsertReagentSupplierLotCertTestDto dto)
    {
        var lot = await _context.ReagentSupplierLots
            .FirstOrDefaultAsync(sl => sl.ControlCodeId == controlCodeId);

        if (lot == null)
        {
            throw new ArgumentException($"Supplier lot with controlCodeId {controlCodeId} not found.");
        }

        if (lot.IsReadonly)
        {
            throw new InvalidOperationException("Cannot modify cert test because supplier lot is readonly.");
        }

        var test = await _context.Tests
            .Include(t => t.TestValues)
            .FirstOrDefaultAsync(t => t.Id == dto.TestId);

        if (test == null || !test.ForCertifiedReference)
        {
            throw new ArgumentException("Selected test is not valid for certified reference.");
        }

        if (dto.Values == null || dto.Values.Count == 0)
        {
            throw new ArgumentException("At least one test value is required.");
        }

        var validKeyIndices = test.TestValues.Select(tv => tv.KeyIdx).ToHashSet();
        if (dto.Values.Select(v => v.Idx).Distinct().Count() != dto.Values.Count)
        {
            throw new ArgumentException("Duplicate index entries are not allowed.");
        }

        if (test.StructureTypeId == 3) // Dictionary
        {
            if (dto.Values.Count < 2)
            {
                throw new ArgumentException("Dictionary tests require at least 2 filled item values.");
            }
            if (dto.Values.Any(v => !validKeyIndices.Contains(v.Idx)))
            {
                throw new ArgumentException("One or more dictionary item indices are invalid for this test.");
            }
        }
        else // Scalar or Array
        {
            if (dto.Values.Count != 1 || dto.Values[0].Idx != 0)
            {
                throw new ArgumentException("Scalar or array tests require exactly one value with idx 0.");
            }
        }

        await using var transaction = await _context.Database.BeginTransactionAsync();

        // Remove any existing cert tests for this lot with a different test_id (cascade deletes their values)
        var otherCertTests = await _context.ReagentSupplierLotCertTests
            .Where(ct => ct.ControlCodeId == controlCodeId && ct.TestId != dto.TestId)
            .ToListAsync();

        if (otherCertTests.Count > 0)
        {
            _context.ReagentSupplierLotCertTests.RemoveRange(otherCertTests);
            await _context.SaveChangesAsync();
        }

        var certTest = await _context.ReagentSupplierLotCertTests
            .Include(ct => ct.ReagentSupplierLotTestValues)
            .FirstOrDefaultAsync(ct => ct.ControlCodeId == controlCodeId && ct.TestId == dto.TestId);

        if (certTest == null)
        {
            certTest = new ReagentSupplierLotCertTest
            {
                ControlCodeId = controlCodeId,
                TestId = dto.TestId,
                TraceabilityStatement = dto.TraceabilityStatement
            };
            _context.ReagentSupplierLotCertTests.Add(certTest);
            await _context.SaveChangesAsync();
        }
        else
        {
            certTest.TraceabilityStatement = dto.TraceabilityStatement;
            if (certTest.ReagentSupplierLotTestValues.Count > 0)
            {
                _context.ReagentSupplierLotTestValues.RemoveRange(certTest.ReagentSupplierLotTestValues);
                await _context.SaveChangesAsync();
            }
        }

        var newValues = dto.Values
            .OrderBy(v => v.Idx)
            .Select(v => new ReagentSupplierLotTestValue
            {
                ControlCodeId = controlCodeId,
                TestId = dto.TestId,
                Idx = v.Idx,
                Value = v.Value,
                UncertaintyValue = v.UncertaintyValue,
                CoverageFactorK = v.CoverageFactorK
            })
            .ToList();

        _context.ReagentSupplierLotTestValues.AddRange(newValues);
        await _context.SaveChangesAsync();
        await transaction.CommitAsync();
    }

    public async Task DeleteSupplierLotCertTest(long controlCodeId)
    {
        var lot = await _context.ReagentSupplierLots
            .FirstOrDefaultAsync(sl => sl.ControlCodeId == controlCodeId);

        if (lot == null)
        {
            throw new ArgumentException($"Supplier lot with controlCodeId {controlCodeId} not found.");
        }

        if (lot.IsReadonly)
        {
            throw new InvalidOperationException("Cannot delete cert test because supplier lot is readonly.");
        }

        var certTests = await _context.ReagentSupplierLotCertTests
            .Where(ct => ct.ControlCodeId == controlCodeId)
            .ToListAsync();

        if (certTests.Count > 0)
        {
            _context.ReagentSupplierLotCertTests.RemoveRange(certTests);
            await _context.SaveChangesAsync();
        }
    }
}


