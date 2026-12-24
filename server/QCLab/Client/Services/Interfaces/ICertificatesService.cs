using QCLab.Client.Dtos;

namespace QCLab.Client.Services.Interfaces
{
    public interface ICertificatesService
    {
        Task<PaginatedCertificatesDto> GetAllCertificates(
            int page,
            int pageSize,
            long? materialId = null,
            int? submissionYear = null,
            int? submissionMonth = null,
            bool isQcPers = false,
            bool isLabOrQcPers = false);
        Task<CertificateDetailDto?> GetCertificate(long id);
        Task<CertificateDetailDto?> GenerateCertificate(GenerateCertificateDto dto, long userId);
        Task UpdateCertificate(long id, UpdateCertificateDto dto);
        Task RefreshTests(long id);
        Task<CertificateAnalysisDto> AnalyzeResults(long id, List<long>? selectedMeasurementIds = null);
        Task<CertificateAnalysisDto> AnalyzeInFlightResults(long specId, long controlCodeId, List<(long MeasurementId, bool HasForm, long TestId, decimal Value, int Idx, decimal? UncertaintyValue, decimal? CoverageFactorK)> currentReportTestRows);
        Task<bool> HasExistingValidCertificates(long id);
        Task SubmitCertificate(long id, CertificateActionDto dto, long userId, string clientIp = "127.0.0.1");
        Task CancelCertificate(long id, CertificateActionDto dto, long userId, string clientIp = "127.0.0.1");
        Task DeleteCertificate(long id, long userId);
        Task<byte[]?> GetCertificatePdf(long id);
        Task<byte[]?> ExportCertificatesExcel(
            long? materialId = null,
            int? submissionYear = null,
            int? submissionMonth = null,
            int? loadedPages = null,
            int pageSize = 15,
            bool isQcPers = false,
            bool isLabOrQcPers = false,
            IHttpClientFactory? clientFactory = null);
        Task<List<CertificationStatusDto>> GetCertificationStatus();
    }
}