using System.ComponentModel.DataAnnotations;
using QCLab.Client.Validation;

namespace QCLab.Client.Dtos;

public class ReagentDto
{
    public long Id { get; set; }

    [Unique("Material", ErrorMessage = "Reagent name is already in use.")]
    [StringLength(65, MinimumLength = 3, ErrorMessage = "Name must be between 3 and 65 characters.")]
    public required string Name { get; set; }

    [Unique("Material", ErrorMessage = "Reagent code is already in use.")]
    [StringLength(10, MinimumLength = 2, ErrorMessage = "Code must be between 2 and 10 characters.")]
    [RegularExpression("^[A-Z][A-Z0-9]*$", ErrorMessage = "Code must start with a letter and contain only uppercase alphanumeric characters.")]
    public required string Code { get; set; }

    public string? Description { get; set; }
    public long? NormId { get; set; }
    public string? NormName { get; set; }
    public bool IsCertifiedReference { get; set; }
    public string? CasNumber { get; set; }
    public bool IsObsolete { get; set; }
    public DateTime DateCreated { get; set; }
    public DateTime? DateObsolete { get; set; }
    public string? CommentsObsolete { get; set; }
}

public class CreateReagentDto
{
    [Unique("Material", ErrorMessage = "Reagent name is already in use.")]
    [StringLength(65, MinimumLength = 3, ErrorMessage = "Name must be between 3 and 65 characters.")]
    public required string Name { get; set; }

    [Unique("Material", ErrorMessage = "Reagent code is already in use.")]
    [StringLength(10, MinimumLength = 2, ErrorMessage = "Code must be between 2 and 10 characters.")]
    [RegularExpression("^[A-Z][A-Z0-9]*$", ErrorMessage = "Code must start with a letter and contain only uppercase alphanumeric characters.")]
    public required string Code { get; set; }

    public string? Description { get; set; }
    public long? NormId { get; set; }
    public bool IsCertifiedReference { get; set; }
    public string? CasNumber { get; set; }
    public bool IsObsolete { get; set; }
}

public class UpdateReagentDto : CreateReagentDto { }

public class ReagentLotStatusDto
{
    public long Id { get; set; }
    public required string Name { get; set; }
}

public class ReagentSupplierDto
{
    public long Id { get; set; }
    public required string Name { get; set; }
}

public class CreateReagentSupplierDto
{
    [StringLength(100, MinimumLength = 1, ErrorMessage = "Supplier name is required.")]
    [Unique("ReagentSupplier", ErrorMessage = "Supplier name is already in use.")]
    public required string Name { get; set; }
}

public class ReagentLotDto
{
    public long ControlCodeId { get; set; }
    public long MaterialId { get; set; }
    public string MaterialName { get; set; } = string.Empty;
    public required string ControlCode { get; set; }
    public bool IsProduced { get; set; }
    public long? ProducedByUserId { get; set; }
    public string? ProducedByUserTag { get; set; }
    public long StatusId { get; set; }
    public string StatusName { get; set; } = string.Empty;
    public decimal Quantity { get; set; }
    public long? UnitId { get; set; }
    public string? UnitName { get; set; }
    public DateOnly ExpirationDate { get; set; }
    public DateTime DateCreated { get; set; }

    // Supplier Lot details (if !IsProduced)
    public long? SupplierId { get; set; }
    public string? SupplierName { get; set; }
    public string? CatalogNumber { get; set; }
    public string? ManufacturerLotNumber { get; set; }
    public string? CertificateOfAnalysisRef { get; set; }
    public string? Comments { get; set; }
    public bool IsReadonly { get; set; }
    public DateTime? DateReadonly { get; set; }
    public bool IsCertifiedReference { get; set; }

    // Production Lot details (if IsProduced)
    public List<long> IngredientControlCodeIds { get; set; } = new();
    public List<string> IngredientControlCodes { get; set; } = new();
    public List<string> IngredientMaterialCodes { get; set; } = new();
}

public class ReagentSupplierLotTestValueDto
{
    public int Idx { get; set; }
    public string? Key { get; set; }
    public string? Note { get; set; }
    public long TypeId { get; set; }
    public string? UnitName { get; set; }
    public decimal Value { get; set; }
    public decimal? UncertaintyValue { get; set; }
    public decimal? CoverageFactorK { get; set; }
}

public class ReagentSupplierLotCertTestDto
{
    public long ControlCodeId { get; set; }
    public long TestId { get; set; }
    public required string TestName { get; set; }
    public required string TestCode { get; set; }
    public long StructureTypeId { get; set; }
    public string? UnitName { get; set; }
    public string? TraceabilityStatement { get; set; }
    public List<ReagentSupplierLotTestValueDto> Values { get; set; } = new();
}

public class UpsertReagentSupplierLotTestValueDto
{
    [Required]
    public int Idx { get; set; }
    [Required]
    public decimal Value { get; set; }
    public decimal? UncertaintyValue { get; set; }
    public decimal? CoverageFactorK { get; set; }
}

public class UpsertReagentSupplierLotCertTestDto
{
    [Required]
    public long TestId { get; set; }
    [StringLength(500)]
    public string? TraceabilityStatement { get; set; }
    [Required]
    public List<UpsertReagentSupplierLotTestValueDto> Values { get; set; } = new();
}

public class CreateSupplierLotDto
{
    public long MaterialId { get; set; }
    [StringLength(50, MinimumLength = 1, ErrorMessage = "Control code is required.")]
    public required string ControlCode { get; set; }
    public long StatusId { get; set; }
    public decimal Quantity { get; set; }
    public long? UnitId { get; set; }
    public DateOnly ExpirationDate { get; set; }

    public long SupplierId { get; set; }
    [StringLength(50)]
    public string? CatalogNumber { get; set; }
    [StringLength(50, MinimumLength = 1, ErrorMessage = "Manufacturer lot number is required.")]
    public required string ManufacturerLotNumber { get; set; }
    [StringLength(255)]
    public string? CertificateOfAnalysisRef { get; set; }
    [StringLength(255)]
    public string? Comments { get; set; }
}

public class UpdateSupplierLotDto
{
    public long StatusId { get; set; }
    public decimal Quantity { get; set; }
    public long? UnitId { get; set; }
    public DateOnly ExpirationDate { get; set; }

    public long SupplierId { get; set; }
    [StringLength(50)]
    public string? CatalogNumber { get; set; }
    [StringLength(50, MinimumLength = 1, ErrorMessage = "Manufacturer lot number is required.")]
    public required string ManufacturerLotNumber { get; set; }
    [StringLength(255)]
    public string? CertificateOfAnalysisRef { get; set; }
    [StringLength(255)]
    public string? Comments { get; set; }
}

public class CreateProductionLotDto
{
    public long MaterialId { get; set; }
    [StringLength(50, MinimumLength = 1, ErrorMessage = "Control code is required.")]
    public required string ControlCode { get; set; }
    public long StatusId { get; set; }
    public decimal Quantity { get; set; }
    public long? UnitId { get; set; }
    public DateOnly ExpirationDate { get; set; }
    public long? ProducedByUserId { get; set; }
    public List<long> IngredientControlCodeIds { get; set; } = new();
}

public class UpdateProductionLotDto
{
    public long StatusId { get; set; }
    public decimal Quantity { get; set; }
    public long? UnitId { get; set; }
    public DateOnly ExpirationDate { get; set; }
    public long? ProducedByUserId { get; set; }
    public List<long> IngredientControlCodeIds { get; set; } = new();
}
