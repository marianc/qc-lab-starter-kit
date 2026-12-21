using System.ComponentModel.DataAnnotations;
using QCLab.Client.Dtos;

namespace QCLab.Client.Validation;

public class EnumListValidatorAttribute : ValidationAttribute
{
    protected override ValidationResult? IsValid(object? value, ValidationContext validationContext)
    {
        var tv = validationContext.ObjectInstance as TestValueDto;
        if (tv == null) return ValidationResult.Success;

        if (tv.TypeId == 4)
        {
            var str = value as string;
            if (string.IsNullOrWhiteSpace(str))
            {
                return new ValidationResult("Enum List is required.", new[] { validationContext.MemberName! });
            }

            var items = str.Split(new[] { '\n', '\r', ',', ';' }, StringSplitOptions.RemoveEmptyEntries)
                           .Select(s => s.Trim())
                           .Where(s => !string.IsNullOrEmpty(s))
                           .Distinct()
                           .ToList();

            if (items.Count < 2)
            {
                return new ValidationResult("At least two items are required in the Enum List (separated by new line, comma or semicolon).", new[] { validationContext.MemberName! });
            }
        }

        return ValidationResult.Success;
    }
}
