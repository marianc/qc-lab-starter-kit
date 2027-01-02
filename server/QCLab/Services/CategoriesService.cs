using Microsoft.EntityFrameworkCore;
using QCLab.Models;
using QCLab.Client.Dtos;
using QCLab.Client.Services.Interfaces;

namespace QCLab.Services;

public class CategoriesService : ICategoriesService
{
    private readonly QualityControlContext _context;

    public CategoriesService(QualityControlContext context)
    {
        _context = context;
    }

    // GET /categories
    public async Task<List<CategoryDto>> GetAllCategories()
    {
        var categories = await _context.Categories
            .Select(c => new CategoryDto
            {
                Id = c.Id,
                Name = c.Name,
                Code = c.Code,
                Description = c.Description,
                IsObsolete = c.IsObsolete,
                DateCreated = c.DateCreated,
                DateObsolete = c.DateObsolete,
                CommentsObsolete = c.CommentsObsolete
            })
            .ToListAsync();

        return categories;
    }

    // GET /categories/{id}
    public async Task<CategoryDto?> GetCategory(long id)
    {
        var category = await _context.Categories.FindAsync(id);

        if (category == null) return null;

        return (new CategoryDto
        {
            Id = category.Id,
            Name = category.Name,
            Code = category.Code,
            Description = category.Description,
            IsObsolete = category.IsObsolete,
            DateCreated = category.DateCreated,
            DateObsolete = category.DateObsolete,
            CommentsObsolete = category.CommentsObsolete
        });
    }

    // POST /categories
    public async Task<IdDto> CreateCategory(CreateCategoryDto dto)
    {
        var category = new Category
        {
            Name = dto.Name,
            Code = dto.Code,
            Description = dto.Description,
            DateCreated = DateTime.UtcNow
        };

        _context.Categories.Add(category);
        await _context.SaveChangesAsync();

        return new() { Id = category.Id };
    }

    // PUT /categories/{id}
    public async Task UpdateCategory(long id, UpdateCategoryDto dto)
    {
        var category = await _context.Categories.FindAsync(id);
        if (category == null) throw new ArgumentException("Category not found");

        category.Name = dto.Name;
        category.Code = dto.Code;
        category.Description = dto.Description;

        await _context.SaveChangesAsync();
    }

    // PUT /categories/{id}/toggle_obsolete
    public async Task ToggleObsolete(long id, ToggleObsoleteDto dto)
    {
        var category = await _context.Categories.FindAsync(id);
        if (category == null) throw new ArgumentException("Category not found");

        category.IsObsolete = dto.IsObsolete;
        category.DateObsolete = dto.IsObsolete ? DateTime.UtcNow : null;
        category.CommentsObsolete = dto.IsObsolete ? dto.Comments : null;
        await _context.SaveChangesAsync();
    }

    // GET /categories/{id}/tests
    public async Task<List<CategoryTestDto>> GetCategoryTests(long id)
    {
        var categoryExists = await _context.Categories.AnyAsync(c => c.Id == id);
        if (!categoryExists) return new();

        var categoryTests = await _context.CategoryTests
            .Where(ct => ct.CategoryId == id && !ct.Test.IsParam)
            .Include(ct => ct.Test)
            .Include(ct => ct.TestValue)
                .ThenInclude(tv => tv.Type)
            .OrderBy(ct => ct.Test.NrOrd)
            .ThenBy(ct => ct.KeyIdx)
            .ToListAsync();

        return categoryTests
            .Select(ct => new CategoryTestDto
            {
                Id = ct.TestId,
                KeyIdx = ct.KeyIdx,
                Name = TestValue.FormatTestName(ct.Test, ct.TestValue),
                Code = TestValue.FormatTestCode(ct.Test, ct.TestValue),
                TypeId = ct.TestValue.TypeId,
                StructureTypeId = ct.Test.StructureTypeId,
                TypeName = ct.TestValue.Type?.Name ?? "",
                NrOrd = ct.Test.NrOrd
            })
            .ToList();
    }

    // PUT /categories/{id}/tests
    public async Task UpdateCategoryTests(long id, UpdateCategoryTestsDto dto)
    {
        var category = await _context.Categories
            .Include(c => c.CategoryTests)
            .FirstOrDefaultAsync(c => c.Id == id);
        if (category == null) throw new ArgumentException("Category not found");

        var desiredKeys = (dto.Tests ?? new List<TestValueKeyDto>())
            .Select(t => (t.TestId, t.KeyIdx))
            .ToHashSet();

        var toRemove = category.CategoryTests
            .Where(ct => !desiredKeys.Contains((ct.TestId, ct.KeyIdx)))
            .ToList();
        if (toRemove.Count > 0)
        {
            _context.CategoryTests.RemoveRange(toRemove);
        }

        var existingKeys = category.CategoryTests
            .Select(ct => (ct.TestId, ct.KeyIdx))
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
                    category.CategoryTests.Add(new CategoryTest
                    {
                        CategoryId = id,
                        TestId = testId,
                        KeyIdx = keyIdx
                    });
                }
            }
        }

        await _context.SaveChangesAsync();
    }
}
