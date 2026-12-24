using QCLab.Client.Dtos;

namespace QCLab.Client.Services.Interfaces
{
    public interface ITestsService
    {
        Task<List<TestDto>> GetAllTests();
        Task<bool> CheckCodeUniqueness(string code, long? id);
        Task<TestDto?> GetTest(long id);
        Task<IdDto> CreateTest(CreateTestDto newTest);
        Task ReorderTests(List<ReorderTestDto> testsData);
        Task UpdateTest(long id, UpdateTestDto testData);
        Task ToggleObsolete(long id, ToggleObsoleteDto dto);
        Task<List<long>> GetCertifiedTestIds();
        Task<List<TestDto>> GetCertifiedReferenceTests();
        Task<List<CertifiedReferenceValueDto>> GetCertifiedReferenceValues(long testId, int[]? requiredIndices = null);
        Task<List<TestEquipmentDto>> GetTestEquipments(long id);
        Task UpdateTestEquipments(long id, UpdateTestEquipmentsDto dto);
        Task<List<TestReagentDto>> GetTestReagents(long id);
        Task UpdateTestReagents(long id, UpdateTestReagentsDto dto);
        Task<List<ValueTypeDto>> GetAllValueTypes();
        Task<List<TestStructureTypeDto>> GetAllTestStructureTypes();
    }
}
