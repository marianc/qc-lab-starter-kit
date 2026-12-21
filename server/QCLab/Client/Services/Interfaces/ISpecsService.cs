using QCLab.Client.Dtos;


namespace QCLab.Client.Services.Interfaces
{
    public interface ISpecsService
    {
        Task<List<SpecDto>> GetAllSpecs(bool isQcPers, bool isLabOrQcPers = false);
        Task<SpecDto?> GetSpec(long id);
        Task<IdDto> CreateSpec(CreateSpecDto dto, long userId);
        Task UpdateSpec(long id, UpdateSpecDto dto, long userId);
        Task<SpecTestDto> AddSpecTest(long id, CreateSpecTestDto dto);
        Task UpdateSpecTest(long id, long testId, int keyIdx, UpdateSpecTestDto dto);
        Task DeleteSpecTest(long id, long testId, int keyIdx);
        Task DeleteSpec(long id);
        Task<SpecDto?> SubmitSpec(long id, SpecActionDto dto, long userId, string clientIp = "127.0.0.1");
        Task CancelSpec(long id, SpecActionDto dto, long userId, string clientIp = "127.0.0.1");
        Task<IdDto> DuplicateSpec(long id, SpecActionDto dto, long userId);
        Task ValidateCondition(string condition);
        Task<byte[]?> GetSpecPdf(long id);
    }
}