using QCLab.Client.Dtos;


namespace QCLab.Client.Services.Interfaces
{
    public interface IFormsService
    {
        Task<List<FormDto>> GetAllForms();
        Task<FormDetailDto?> GetForm(long id);
        Task<IdDto> CreateForm(CreateFormDto dto, long userId);
        Task UpdateForm(long id, UpdateFormDto dto, long userId);
        Task<List<FormParamValueDto>> GetFormParamValues(long id);
        Task ReorderFormParamValues(long id, List<ReorderFormParamValueDto> reorderedParams);
        Task BatchUpdateFormParamValues(long id, List<BatchUpdateFormParamValueDto> paramsData);
        Task<IdDto> AddFormParamValue(long id, CreateFormParamValueDto dto);
        Task UpdateFormParamValue(long id, long testId, int keyIdx, UpdateFormParamValueDto dto);
        Task UpdateFormParamValue(long id, long testId, UpdateFormParamValueDto dto) => UpdateFormParamValue(id, testId, 0, dto);
        Task DeleteFormParamValue(long id, long testId, int keyIdx);
        Task DeleteFormParamValue(long id, long testId) => DeleteFormParamValue(id, testId, 0);
        Task SubmitForm(long id, FormActionDto dto, long userId);
        Task ValidateForm(long id, FormActionDto dto, long userId, string clientIp = "127.0.0.1");
        Task CancelForm(long id, FormActionDto dto, long userId, string clientIp = "127.0.0.1");
        Task ReactivateForm(long id);
        Task<IdDto> DuplicateForm(long id, FormActionDto dto, long userId);
        Task ValidateFormula(long formId, long testId, bool isCalculated, string? formula, int keyIdx = 0);
        Task ValidateCondition(string condition);
        Task<Dictionary<string, object>> EvaluateFormCalculations(long formId, Dictionary<string, object> measurementData);
    }
}