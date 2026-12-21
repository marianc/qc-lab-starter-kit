using System.ComponentModel.DataAnnotations;
using QCLab.Client.Validation;

namespace QCLab.Client.Dtos;

public class TestValueDto
{
    public int KeyIdx { get; set; }

    [StringLength(50, MinimumLength = 2, ErrorMessage = "Code must be between 2 and 50 characters.")]
    [RegularExpression(@"^(?!.*__)[a-zA-Z][a-zA-Z0-9_]*[a-zA-Z0-9]$", ErrorMessage = "Code must start with a letter, end with an alphanumeric character, contain only alphanumeric characters and underscores, and cannot have consecutive underscores.")]
    public string Key { get; set; } = string.Empty;

    public string? Note { get; set; }

    [Range(1, long.MaxValue, ErrorMessage = "Value Type is required.")]
    public long TypeId { get; set; }

    public string TypeName { get; set; } = string.Empty;

    public List<string>? Enums { get; set; }

    [EnumListValidator]
    public string? EnumListString { get; set; }

    public long? UnitId { get; set; }

    public string? UnitName { get; set; }

    public decimal? RelativeUncertaintyPct { get; set; }

    public decimal? DefaultCoverageFactorK { get; set; }
}

public class TestDto
{
    public long Id { get; set; }

    [Required(ErrorMessage = "Name is required.")]
    [StringLength(50, MinimumLength = 3, ErrorMessage = "Name must be between 3 and 50 characters.")]
    public required string Name { get; set; }

    [Required(ErrorMessage = "Code is required.")]
    [Unique("Test", ErrorMessage = "Test code is already in use.")]
    [StringLength(50, MinimumLength = 2, ErrorMessage = "Code must be between 2 and 50 characters.")]
    [RegularExpression(@"^(?!.*__)[a-zA-Z][a-zA-Z0-9_]*[a-zA-Z0-9]$", ErrorMessage = "Code must start with a letter, end with an alphanumeric character, contain only alphanumeric characters and underscores, and cannot have consecutive underscores.")]
    public required string Code { get; set; }

    public string? Description { get; set; }

    public long StructureTypeId { get; set; } = 1;

    public string StructureTypeName { get; set; } = string.Empty;

    public bool IsParam { get; set; }
    public bool ForEnvironmentalControl { get; set; }
    public bool ForCertification { get; set; }
    public bool ForCertifiedReference { get; set; }
    public long? NormId { get; set; }

    [StringLength(50, ErrorMessage = "Norm Ref must be maximum 50 characters.")]
    public string? NormRef { get; set; }

    public long? SopId { get; set; }

    public bool IsFormValidated { get; set; }
    public DateTime? DateFormValidated { get; set; }
    public long NrOrd { get; set; }
    public bool IsObsolete { get; set; }
    public DateTime? DateCreated { get; set; }
    public DateTime? DateObsolete { get; set; }
    public string? CommentsObsolete { get; set; }

    public List<TestValueDto> TestValues { get; set; } = new();
}

public class CreateTestDto
{
    [Required(ErrorMessage = "Name is required.")]
    [StringLength(50, MinimumLength = 3, ErrorMessage = "Name must be between 3 and 50 characters.")]
    public required string Name { get; set; }

    [Required(ErrorMessage = "Code is required.")]
    [Unique("Test", ErrorMessage = "Test code is already in use.")]
    [StringLength(50, MinimumLength = 2, ErrorMessage = "Code must be between 2 and 50 characters.")]
    [RegularExpression(@"^(?!.*__)[a-zA-Z][a-zA-Z0-9_]*[a-zA-Z0-9]$", ErrorMessage = "Code must start with a letter, end with an alphanumeric character, contain only alphanumeric characters and underscores, and cannot have consecutive underscores.")]
    public required string Code { get; set; }

    public string? Description { get; set; }

    public long StructureTypeId { get; set; } = 1;

    public bool IsParam { get; set; }
    public bool ForEnvironmentalControl { get; set; }
    public bool ForCertification { get; set; }
    public bool ForCertifiedReference { get; set; }
    public long? NormId { get; set; }

    [StringLength(50, ErrorMessage = "Norm Ref must be maximum 50 characters.")]
    public string? NormRef { get; set; }

    public long? SopId { get; set; }

    public long NrOrd { get; set; }
    public bool IsObsolete { get; set; }

    public List<TestValueDto> TestValues { get; set; } = new();
}

public class UpdateTestDto : CreateTestDto { }

public class ReorderTestDto
{
    public long Id { get; set; }
    public long NrOrd { get; set; }
}

public class TestEquipmentDto
{
    public long Id { get; set; }
    public required string EquipmentCode { get; set; }
    public required string Name { get; set; }
    public string? SerialNumber { get; set; }
    public string? Status { get; set; }
}

public class UpdateTestEquipmentsDto
{
    public List<long> EquipmentIds { get; set; } = new();
}

public class TestReagentDto
{
    public long Id { get; set; }
    public required string Code { get; set; }
    public required string Name { get; set; }
    public string? CasNumber { get; set; }
}

public class UpdateTestReagentsDto
{
    public List<long> MaterialIds { get; set; } = new();
}

public class ValueTypeDto
{
    public long Id { get; set; }
    public required string Name { get; set; }
}

public class TestStructureTypeDto
{
    public long Id { get; set; }
    public required string Name { get; set; }
}
