using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using QCLab.Client.Dtos;
using QCLab.Client.Services.Interfaces;
using QCLab.Client.Validation;
using QCLab.Middleware;
using QCLab.Models;
using QCLab.Services;
using QCLab.Interceptors;
using QCLab.Utils;

namespace QCLab
{
    public class Program
    {
        public static void Main(string[] args)
        {
            var builder = WebApplication.CreateBuilder(args);

            var tenantTag = Environment.GetEnvironmentVariable("TENANT_TAG") ?? "Default";
            var connectionString = Environment.GetEnvironmentVariable("CONNECTION_STRING") ?? builder.Configuration.GetConnectionString("DefaultConnection");

            builder.Services.AddDataProtection()
                .PersistKeysToFileSystem(new DirectoryInfo("/app/keys"))
                .SetApplicationName($"QCLab_{tenantTag}");

            // Add services to the container.
            builder.Services.AddRazorComponents();
            builder.Services.AddHttpContextAccessor();
            builder.Services.AddSingleton<AuditSessionDbCommandInterceptor>();

            builder.Services.AddDbContext<QualityControlContext>((sp, options) =>
            {
                options.UseNpgsql(connectionString);
                var interceptor = sp.GetRequiredService<AuditSessionDbCommandInterceptor>();
                options.AddInterceptors(interceptor);
            },
            ServiceLifetime.Transient,
            ServiceLifetime.Transient);

            builder.Services.AddHttpClient();
            builder.Services.AddTransient<IUniquenessChecker, UniquenessChecker>();
            builder.Services.AddTransient<ElectronicSignatureService>();

            // Auth Services
            builder.Services.AddTransient<AuthService>();
            builder.Services.AddTransient<IAuthService>(sp => sp.GetRequiredService<AuthService>());
            builder.Services.AddHttpContextAccessor();
            builder.Services.AddAuthentication(options =>
                {
                    options.DefaultScheme = "CustomCookie";
                    options.DefaultChallengeScheme = "CustomCookie";
                })
                .AddCookie("CustomCookie", options =>
                {
                    options.LoginPath = "/login";
                    options.LogoutPath = "/logout";
                    options.ExpireTimeSpan = TimeSpan.FromHours(12);
                    options.Cookie.Name = $"QCLabSession_{tenantTag}";
                });
            builder.Services.AddAuthorization(options =>
            {
                options.AddPolicy("AdminOnly", policy => policy.RequireRole("Admin"));
                options.AddPolicy("QcPersOnly", policy => policy.RequireRole("QcPers"));
                options.AddPolicy("LabPersOnly", policy => policy.RequireRole("LabPers"));
                options.AddPolicy("LabOrQcPersOnly", policy => policy.RequireAssertion(ctx => 
                    ctx.User.IsInRole("LabPers") || ctx.User.IsInRole("QcPers")));
            });
            builder.Services.AddCascadingAuthenticationState();

            // Register application services
            builder.Services.AddTransient<ICategoriesService, CategoriesService>();
            builder.Services.AddTransient<ICertificatesService, CertificatesService>();
            builder.Services.AddTransient<IControlCodesService, ControlCodesService>();
            builder.Services.AddTransient<IFormGroupsService, FormGroupsService>();
            builder.Services.AddTransient<IFormsService, FormsService>();
            builder.Services.AddTransient<IMaterialsService, MaterialsService>();
            builder.Services.AddTransient<IEquipmentsService, EquipmentsService>();
            builder.Services.AddTransient<IMeasurementsService, MeasurementsService>();
            builder.Services.AddTransient<INormsService, NormsService>();
            builder.Services.AddTransient<ISopsService, SopsService>();
            builder.Services.AddTransient<IReceptionsService, ReceptionsService>();
            builder.Services.AddTransient<IReportsService, ReportsService>();
            builder.Services.AddTransient<ISpecsService, SpecsService>();
            builder.Services.AddTransient<ITestsService, TestsService>();
            builder.Services.AddTransient<IUnitsService, UnitsService>();
            builder.Services.AddTransient<IUsersService, UsersService>();
            builder.Services.AddTransient<IFormEvalsService, FormEvalsService>();
            builder.Services.AddTransient<IReagentsService, ReagentsService>();
            builder.Services.AddTransient<IWorksheetService, WorksheetService>();

            builder.Services.AddCors(options =>
            {
                options.AddPolicy("ReactClient", policy =>
                {
                    policy.WithOrigins("http://localhost:5173", "http://localhost:8081", "http://localhost:8082", "http://localhost:8083", "http://localhost:8084", "http://localhost:8085", "http://localhost:8086", "http://localhost:8087")
                          .AllowAnyHeader()
                          .AllowAnyMethod()
                          .AllowCredentials();
                });
            });

            var app = builder.Build();

            app.UseForwardedHeaders(new ForwardedHeadersOptions
            {
                ForwardedHeaders = Microsoft.AspNetCore.HttpOverrides.ForwardedHeaders.All
            });

            // Configure the HTTP request pipeline.
            if (!app.Environment.IsDevelopment())
            {
                app.UseExceptionHandler("/Error");
            }

            app.UseStatusCodePagesWithReExecute("/not-found", createScopeForStatusCodePages: true);
            
            app.UseStaticFiles();

            app.UseCors("ReactClient");

            app.UseAuthentication();
            app.UseMiddleware<SessionAuthMiddleware>();

            // Protect all /api endpoints except login
            app.Use(async (context, next) =>
            {
                if (context.Request.Path.StartsWithSegments("/api") &&
                    !context.Request.Path.StartsWithSegments("/api/auth/login"))
                {
                    if (context.User.Identity?.IsAuthenticated != true)
                    {
                        context.Response.StatusCode = StatusCodes.Status401Unauthorized;
                        return;
                    }

                    var mustChangeClaim = context.User.FindFirst("MustChangePassword");
                    if (mustChangeClaim != null && mustChangeClaim.Value == "true")
                    {
                        if (!context.Request.Path.StartsWithSegments("/api/auth"))
                        {
                            context.Response.StatusCode = StatusCodes.Status403Forbidden;
                            return;
                        }
                    }
                }
                await next();
            });

            app.UseAuthorization();
            app.UseAntiforgery();

            app.MapStaticAssets().AllowAnonymous();

            // API Route Group with Antiforgery Disabled
            var apiGroup = app.MapGroup("/api").DisableAntiforgery();

            // Auth Endpoints
            apiGroup.MapPost("/auth/login", async ([FromBody] LoginRequest request, IAuthService authService) => 
            {
                var user = await authService.Login(request);
                return user != null ? Results.Ok(user) : Results.Unauthorized();
            }).AllowAnonymous();

            apiGroup.MapPost("/auth/logout", async (IAuthService authService) => 
            {
                await authService.Logout();
                return Results.Ok();
            });

            apiGroup.MapGet("/auth/me", async (IAuthService authService) => 
            {
                var user = await authService.GetCurrentUser();
                return user != null ? Results.Ok(user) : Results.Unauthorized();
            });

            apiGroup.MapPost("/auth/change-password", async ([FromBody] ChangePasswordDto dto, IAuthService authService) => 
            {
                var success = await authService.ChangePassword(dto);
                return success ? Results.Ok() : Results.BadRequest();
            });

            // Validation
            apiGroup.MapGet("/validate/unique", (string entity, string property, string value, long? id, string? scope_id, IUniquenessChecker checker) =>
            {
                bool isUnique;
                if (!string.IsNullOrEmpty(scope_id))
                {
                    isUnique = checker.IsUniqueScoped(entity, property, value, id, scope_id);
                }
                else
                {
                    isUnique = checker.IsUnique(entity, property, value, id);
                }
                return Results.Ok(new { is_unique = isUnique });
            });

            apiGroup.MapGet("/validate/formula", async (long formId, long testId, bool isCalculated, string? formula, int? keyIdx, IFormsService s) =>
            {
                try
                {
                    await s.ValidateFormula(formId, testId, isCalculated, formula, keyIdx ?? 0);
                    return Results.Ok(new { valid = true });
                }
                catch (Exception ex)
                {
                    return Results.Ok(new { valid = false, msg = ex.Message });
                }
            });

            // Categories
            apiGroup.MapGet("/categories", (ICategoriesService categoriesService) => categoriesService.GetAllCategories());
            apiGroup.MapGet("/categories/{id}", (long id, ICategoriesService categoriesService) => categoriesService.GetCategory(id));
            apiGroup.MapPost("/categories", async ([FromBody] CreateCategoryDto dto, ICategoriesService categoriesService) =>
            {
                try { return Results.Ok(await categoriesService.CreateCategory(dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/categories/{id}", async (long id, [FromBody] UpdateCategoryDto dto, ICategoriesService categoriesService) =>
            {
                try { await categoriesService.UpdateCategory(id, dto); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapGet("/categories/{id}/tests", (long id, ICategoriesService categoriesService) => categoriesService.GetCategoryTests(id));
            apiGroup.MapPut("/categories/{id}/tests", (long id, [FromBody] UpdateCategoryTestsDto dto, ICategoriesService categoriesService) => categoriesService.UpdateCategoryTests(id, dto)).RequireQcPers();
            apiGroup.MapPut("/categories/{id}/toggle_obsolete", (long id, [FromBody] ToggleObsoleteDto dto, ICategoriesService categoriesService) => categoriesService.ToggleObsolete(id, dto)).RequireQcPers();

            // Certificates
            apiGroup.MapGet("/certificates", async (
                [FromQuery] int page,
                [FromQuery] int pageSize,
                [FromQuery] long? materialId,
                [FromQuery] int? submissionYear,
                [FromQuery] int? submissionMonth,
                HttpContext httpContext,
                ICertificatesService s) =>
            {
                try
                {
                    bool isQcPers = httpContext.User.IsInRole("QcPers");
                    bool isLabOrQcPers = httpContext.User.IsInRole("LabPers") || isQcPers;
                    return Results.Ok(await s.GetAllCertificates(page, pageSize, materialId, submissionYear, submissionMonth, isQcPers, isLabOrQcPers));
                }
                catch (Exception ex)
                {
                    Console.Error.WriteLine($"Error in GET /certificates: {ex}");
                    return Results.BadRequest(new { msg = ex.Message, detail = ex.StackTrace });
                }
            });

            apiGroup.MapGet("/certificates/export-excel", async (
                ICertificatesService s,
                [FromQuery] long? materialId,
                [FromQuery] int? submissionYear,
                [FromQuery] int? submissionMonth,
                [FromQuery] int? loadedPages,
                HttpContext httpContext,
                [FromServices] IHttpClientFactory clientFactory) =>
            {
                try
                {
                    bool isQcPers = httpContext.User.IsInRole("QcPers");
                    bool isLabOrQcPers = httpContext.User.IsInRole("LabPers") || isQcPers;
                    var excelBytes = await s.ExportCertificatesExcel(materialId, submissionYear, submissionMonth, loadedPages, 15, isQcPers, isLabOrQcPers, clientFactory);
                    if (excelBytes == null) return Results.NotFound();
                    return Results.File(excelBytes, "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "quality_certificates.xlsx");
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            });
            apiGroup.MapGet("/certificates/{id}", (long id, ICertificatesService s) => s.GetCertificate(id));
            apiGroup.MapGet("/certificates/{id}/has_existing", async (long id, ICertificatesService s) => new { hasExisting = await s.HasExistingValidCertificates(id) });
            apiGroup.MapPost("/certificates/generate", ([FromBody] GenerateCertificateDto dto, ICertificatesService s, HttpContext httpContext) => s.GenerateCertificate(dto, AuthUtils.GetCurrentUserId(httpContext))).RequireQcPers();
            apiGroup.MapPut("/certificates/{id}", (long id, [FromBody] UpdateCertificateDto dto, ICertificatesService s) => s.UpdateCertificate(id, dto)).RequireQcPers();
            apiGroup.MapPut("/certificates/{id}/refresh_tests", (long id, ICertificatesService s) => s.RefreshTests(id)).RequireQcPers();
            apiGroup.MapPost("/certificates/{id}/analyze_results", async (long id, [FromBody] CertificateSelectionRequestDto? dto, ICertificatesService s) => 
                await s.AnalyzeResults(id, dto?.SelectedMeasurementIds));
            apiGroup.MapPut("/certificates/{id}/submit", async (long id, [FromBody] CertificateActionDto dto, ICertificatesService s, HttpContext httpContext) =>
            {
                long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                var clientIp = httpContext.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
                await s.SubmitCertificate(id, dto, userId, clientIp);
                return Results.Ok();
            }).RequireQcPers();
            apiGroup.MapPut("/certificates/{id}/cancel", async (long id, [FromBody] CertificateActionDto dto, ICertificatesService s, HttpContext httpContext) =>
            {
                long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                var clientIp = httpContext.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
                await s.CancelCertificate(id, dto, userId, clientIp);
                return Results.Ok();
            }).RequireQcPers();
            apiGroup.MapDelete("/certificates/{id}", async (long id, HttpContext httpContext, ICertificatesService s) =>
            {
                try
                {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    await s.DeleteCertificate(id, userId);
                    return Results.Ok(new { success = true });
                }
                catch (UnauthorizedAccessException)
                {
                    return Results.StatusCode(StatusCodes.Status403Forbidden);
                }
                catch (InvalidOperationException ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
                catch (ArgumentException ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            }).RequireQcPers();
            apiGroup.MapGet("/certificates/{id}/pdf", async (long id, ICertificatesService s) =>
            {
                var pdfBytes = await s.GetCertificatePdf(id);
                if (pdfBytes == null) return Results.NotFound();
                return Results.File(pdfBytes, "application/pdf", $"quality_certificate_{id}.pdf");
            });

            // Certification Status
            apiGroup.MapGet("/certification_status", (ICertificatesService s) => s.GetCertificationStatus());

            // Control Codes
            apiGroup.MapGet("/control_codes", (IControlCodesService s) => s.GetAllControlCodes());
            apiGroup.MapGet("/control_codes/by_material/{material_id}", (long material_id, IControlCodesService s) => s.GetControlCodesByMaterial(material_id));
            apiGroup.MapPost("/control_codes", ([FromBody] CreateControlCodeDto dto, IControlCodesService s) => s.CreateControlCode(dto));

            // Form Groups
            apiGroup.MapGet("/form_groups", (IFormGroupsService s) => s.GetAllFormGroups());
            apiGroup.MapGet("/form_groups/{id}", (long id, IFormGroupsService s) => s.GetFormGroup(id));
            apiGroup.MapPost("/form_groups", ([FromBody] CreateFormGroupDto dto, IFormGroupsService s) => s.CreateFormGroup(dto)).RequireQcPers();
            apiGroup.MapPut("/form_groups/{id}", (long id, [FromBody] UpdateFormGroupDto dto, IFormGroupsService s) => s.UpdateFormGroup(id, dto)).RequireQcPers();
            apiGroup.MapPut("/form_groups", ([FromBody] List<UpdateFormGroupDto> dtos, IFormGroupsService s) => s.BulkUpdateFormGroups(dtos)).RequireQcPers();
            apiGroup.MapDelete("/form_groups/{id}", (long id, IFormGroupsService s) => s.DeleteFormGroup(id)).RequireQcPers();
            apiGroup.MapGet("/form_groups/{id}/forms", (long id, IFormGroupsService s) => s.GetFormsByGroup(id));

            // Forms
            apiGroup.MapGet("/forms", (IFormsService s) => s.GetAllForms());
            apiGroup.MapGet("/forms/{id}", (long id, IFormsService s) => s.GetForm(id));
            apiGroup.MapPost("/forms", ([FromBody] CreateFormDto dto, IFormsService s, HttpContext httpContext) => {
                long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                return s.CreateForm(dto, userId);
            }).RequireQcPers();
            apiGroup.MapPut("/forms/{id}", (long id, [FromBody] UpdateFormDto dto, IFormsService s, HttpContext httpContext) => {
                long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                return s.UpdateForm(id, dto, userId);
            }).RequireQcPers();
            apiGroup.MapGet("/forms/{id}/params", (long id, IFormsService s) => s.GetFormParamValues(id));
            apiGroup.MapPut("/forms/{id}/params/reorder", (long id, [FromBody] List<ReorderFormParamValueDto> dtos, IFormsService s) => s.ReorderFormParamValues(id, dtos)).RequireQcPers();
            apiGroup.MapPut("/forms/{id}/params/batch-update", (long id, [FromBody] List<BatchUpdateFormParamValueDto> dtos, IFormsService s) => s.BatchUpdateFormParamValues(id, dtos)).RequireQcPers();
            apiGroup.MapPost("/forms/{id}/params", async (long id, [FromBody] CreateFormParamValueDto dto, IFormsService s) =>
            {
                try { return Results.Ok(await s.AddFormParamValue(id, dto)); }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/forms/{id}/params/{testId}", async (long id, long testId, [FromBody] UpdateFormParamValueDto dto, IFormsService s) =>
            {
                try { await s.UpdateFormParamValue(id, testId, dto); return Results.Ok(); }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/forms/{id}/params/{testId}/{keyIdx}", async (long id, long testId, int keyIdx, [FromBody] UpdateFormParamValueDto dto, IFormsService s) =>
            {
                try { await s.UpdateFormParamValue(id, testId, keyIdx, dto); return Results.Ok(); }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapDelete("/forms/{id}/params/{testId}", async (long id, long testId, IFormsService s) =>
            {
                try { await s.DeleteFormParamValue(id, testId); return Results.Ok(); }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapDelete("/forms/{id}/params/{testId}/{keyIdx}", async (long id, long testId, int keyIdx, IFormsService s) =>
            {
                try { await s.DeleteFormParamValue(id, testId, keyIdx); return Results.Ok(); }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/forms/{id}/submit", async (long id, [FromBody] FormActionDto dto, IFormsService s, HttpContext httpContext) =>
            {
                try {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    await s.SubmitForm(id, dto, userId);
                    return Results.Ok();
                }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/forms/{id}/validate", async (long id, [FromBody] FormActionDto dto, IFormsService s, HttpContext httpContext) =>
            {
                try
                {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    var clientIp = httpContext.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
                    await s.ValidateForm(id, dto, userId, clientIp);
                    return Results.Ok();
                }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/forms/{id}/cancel", async (long id, [FromBody] FormActionDto dto, IFormsService s, HttpContext httpContext) =>
            {
                try {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    var clientIp = httpContext.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
                    await s.CancelForm(id, dto, userId, clientIp);
                    return Results.Ok();
                }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/forms/{id}/reactivate", async (long id, IFormsService s) =>
            {
                try { await s.ReactivateForm(id); return Results.Ok(); }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPost("/forms/{id}/duplicate", async (long id, [FromBody] FormActionDto dto, IFormsService s, HttpContext httpContext) =>
            {
                try {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    return Results.Ok(await s.DuplicateForm(id, dto, userId));
                }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();

            // Form Evals
            apiGroup.MapGet("/forms/{id}/evals", (long id, IFormEvalsService s) => s.GetFormEvals(id));
            apiGroup.MapGet("/form-evals/{id}", (long id, IFormEvalsService s) => s.GetFormEval(id));
            apiGroup.MapPost("/form-evals", ([FromBody] CreateFormEvalDto dto, IFormEvalsService s) => s.CreateFormEval(dto)).RequireQcPers();
            apiGroup.MapPut("/form-evals/{id}", (long id, [FromBody] UpdateFormEvalDto dto, IFormEvalsService s) => s.UpdateFormEval(id, dto)).RequireQcPers();
            apiGroup.MapDelete("/form-evals/{id}", (long id, IFormEvalsService s) => s.DeleteFormEval(id)).RequireQcPers();
            apiGroup.MapPost("/form-evals/{id}/calculate", (long id, IFormEvalsService s) => s.CalculateFormEval(id)).RequireQcPers();

            // Equipments
            apiGroup.MapGet("/equipments", (IEquipmentsService s) => s.GetAllEquipments());
            apiGroup.MapGet("/equipments/statuses", (IEquipmentsService s) => s.GetEquipmentStatuses());
            apiGroup.MapGet("/equipment_calibration_statuses", (IEquipmentsService s) => s.GetEquipmentCalibrationStatuses());
            apiGroup.MapGet("/equipments/{id}", (long id, IEquipmentsService s) => s.GetEquipment(id));
            apiGroup.MapPost("/equipments", async ([FromBody] CreateEquipmentDto dto, IEquipmentsService s) =>
            {
                try { return Results.Ok(await s.CreateEquipment(dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/equipments/{id}", async (long id, [FromBody] UpdateEquipmentDto dto, IEquipmentsService s) =>
            {
                try { await s.UpdateEquipment(id, dto); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapGet("/equipments/{id}/calibrations", (long id, IEquipmentsService s) => s.GetEquipmentCalibrations(id));
            apiGroup.MapPost("/equipments/{id}/calibrations", async (long id, [FromBody] CreateEquipmentCalibrationDto dto, IEquipmentsService s) =>
            {
                try { return Results.Ok(await s.AddEquipmentCalibration(id, dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/equipment-calibrations/{calibrationId}", async (long calibrationId, [FromBody] CreateEquipmentCalibrationDto dto, IEquipmentsService s) =>
            {
                try { await s.UpdateEquipmentCalibration(calibrationId, dto); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();

            // Reagents & Lots
            apiGroup.MapGet("/reagents", (IReagentsService s) => s.GetAllReagents());
            apiGroup.MapGet("/reagents/statuses", (IReagentsService s) => s.GetReagentLotStatuses());
            apiGroup.MapGet("/reagent_suppliers", (IReagentsService s) => s.GetAllSuppliers());
            apiGroup.MapPost("/reagent_suppliers", async ([FromBody] CreateReagentSupplierDto dto, IReagentsService s) =>
            {
                try { return Results.Ok(await s.CreateSupplier(dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireLabOrQcPers();
            apiGroup.MapGet("/reagents/{id}", (long id, IReagentsService s) => s.GetReagent(id));
            apiGroup.MapPost("/reagents", async ([FromBody] CreateReagentDto dto, IReagentsService s) =>
            {
                try { return Results.Ok(await s.CreateReagent(dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireLabOrQcPers();
            apiGroup.MapPut("/reagents/{id}", async (long id, [FromBody] UpdateReagentDto dto, IReagentsService s) =>
            {
                try { await s.UpdateReagent(id, dto); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireLabOrQcPers();
            apiGroup.MapPut("/reagents/{id}/toggle_obsolete", (long id, [FromBody] ToggleObsoleteDto dto, IReagentsService s) => s.ToggleObsolete(id, dto)).RequireLabOrQcPers();
            apiGroup.MapGet("/reagents/{id}/lots", (long id, IReagentsService s) => s.GetReagentLots(id));
            apiGroup.MapGet("/reagent_lots/active", (IReagentsService s) => s.GetAllActiveReagentLots());
            apiGroup.MapGet("/reagent_lots/{controlCodeId}", (long controlCodeId, IReagentsService s) => s.GetReagentLot(controlCodeId));
            apiGroup.MapPost("/reagents/supplier_lots", async ([FromBody] CreateSupplierLotDto dto, IReagentsService s) =>
            {
                try { return Results.Ok(await s.CreateSupplierLot(dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireLabOrQcPers();
            apiGroup.MapPut("/reagents/supplier_lots/{controlCodeId}", async (long controlCodeId, [FromBody] UpdateSupplierLotDto dto, IReagentsService s) =>
            {
                try { await s.UpdateSupplierLot(controlCodeId, dto); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireLabOrQcPers();
            apiGroup.MapPost("/reagents/production_lots", async ([FromBody] CreateProductionLotDto dto, IReagentsService s) =>
            {
                try { return Results.Ok(await s.CreateProductionLot(dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireLabOrQcPers();
            apiGroup.MapPut("/reagents/production_lots/{controlCodeId}", async (long controlCodeId, [FromBody] UpdateProductionLotDto dto, IReagentsService s) =>
            {
                try { await s.UpdateProductionLot(controlCodeId, dto); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireLabOrQcPers();
            apiGroup.MapGet("/reagent_supplier_lots/{controlCodeId}/cert_test", (long controlCodeId, IReagentsService s) => s.GetSupplierLotCertTest(controlCodeId));
            apiGroup.MapPost("/reagent_supplier_lots/{controlCodeId}/cert_test", async (long controlCodeId, [FromBody] UpsertReagentSupplierLotCertTestDto dto, IReagentsService s) =>
            {
                try { await s.UpsertSupplierLotCertTest(controlCodeId, dto); return Results.Ok(); }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireLabOrQcPers();
            apiGroup.MapDelete("/reagent_supplier_lots/{controlCodeId}/cert_test", async (long controlCodeId, IReagentsService s) =>
            {
                try { await s.DeleteSupplierLotCertTest(controlCodeId); return Results.Ok(); }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireLabOrQcPers();

            // Materials
            apiGroup.MapGet("/materials", (HttpContext httpContext, IMaterialsService s) => 
            {
                bool isLabOrQcPers = httpContext.User.IsInRole("LabPers") || httpContext.User.IsInRole("QcPers") || httpContext.User.IsInRole("Admin");
                return s.GetAllMaterials(isLabOrQcPers);
            });
            apiGroup.MapGet("/materials/with_valid_spec", (HttpContext httpContext, IMaterialsService s) => 
            {
                bool isLabOrQcPers = httpContext.User.IsInRole("LabPers") || httpContext.User.IsInRole("QcPers") || httpContext.User.IsInRole("Admin");
                return s.GetMaterialsWithValidSpec(isLabOrQcPers);
            });
            apiGroup.MapGet("/materials/{id}", (long id, HttpContext httpContext, IMaterialsService s) => 
            {
                bool isLabOrQcPers = httpContext.User.IsInRole("LabPers") || httpContext.User.IsInRole("QcPers") || httpContext.User.IsInRole("Admin");
                return s.GetMaterial(id, isLabOrQcPers);
            });
            apiGroup.MapPost("/materials", async ([FromBody] CreateMaterialDto dto, IMaterialsService s) =>
            {
                try { return Results.Ok(await s.CreateMaterial(dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/materials/{id}", async (long id, [FromBody] UpdateMaterialDto dto, IMaterialsService s) =>
            {
                try { await s.UpdateMaterial(id, dto); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapGet("/materials/{id}/tests", (long id, IMaterialsService s) => s.GetMaterialTests(id));
            apiGroup.MapPut("/materials/{id}/tests", (long id, [FromBody] UpdateMaterialTestsDto dto, IMaterialsService s) => s.UpdateMaterialTests(id, dto)).RequireQcPers();
            apiGroup.MapPut("/materials/{id}/toggle_obsolete", (long id, [FromBody] ToggleObsoleteDto dto, IMaterialsService s) => s.ToggleObsolete(id, dto)).RequireQcPers();
            apiGroup.MapGet("/materials/{id}/control_codes", (long id, IMaterialsService s) => s.GetControlCodes(id));
            apiGroup.MapGet("/materials/{id}/control_codes_for_certificate", (long id, IMaterialsService s) => s.GetControlCodesForCertificate(id));

            // Measurements
            apiGroup.MapGet("/measurement_tests/{id}", (long id, IMeasurementsService s) => s.GetMeasurementTest(id));
            apiGroup.MapGet("/measurements/{id}/equipments", (long id, IMeasurementsService s) => s.GetMeasurementEquipments(id));
            apiGroup.MapGet("/measurements/{id}/sop_versions", (long id, IMeasurementsService s) => s.GetMeasurementSopVersions(id));
            apiGroup.MapGet("/measurements/{id}/reagent_lots", (long id, IMeasurementsService s) => s.GetMeasurementReagentLots(id));
            apiGroup.MapGet("/measurements/{id}/applicable_reagent_lots", (long id, IMeasurementsService s) => s.GetMeasurementApplicableReagentLots(id));
            apiGroup.MapGet("/measurements/{id}/applicable_sop_versions", (long id, IMeasurementsService s) => s.GetMeasurementApplicableSopVersions(id));
            apiGroup.MapPut("/measurements/{id}/equipments", (long id, [FromBody] UpdateTestEquipmentsDto dto, IMeasurementsService s) => s.UpdateMeasurementEquipments(id, dto)).RequireLabPers();
            apiGroup.MapPut("/measurements/{id}/sop_versions", async (long id, [FromBody] UpdateMeasurementSopVersionsDto dto, IMeasurementsService s) => 
            {
                await s.UpdateMeasurementSopVersions(id, dto);
                return Results.Ok();
            }).RequireLabPers();
            apiGroup.MapPut("/measurements/{id}/reagent_lots", async (long id, [FromBody] UpdateMeasurementReagentLotsDto dto, IMeasurementsService s) => 
            {
                await s.UpdateMeasurementReagentLots(id, dto);
                return Results.Ok();
            }).RequireLabPers();
            apiGroup.MapPut("/measurement_tests/{id}", async (long id, [FromBody] UpdateMeasurementTestBulkDto dto, HttpContext httpContext, IMeasurementsService s) => 
            {
                try
                {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    await s.UpdateMeasurementTest(id, dto, userId);
                    return Results.Ok();
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            }).RequireLabPers();
            apiGroup.MapGet("/measurement_params/{id}", (long id, IMeasurementsService s) => s.GetMeasurementParam(id));
            apiGroup.MapPut("/measurement_params/{id}", async (long id, [FromBody] UpdateMeasurementParamDto dto, HttpContext httpContext, IMeasurementsService s) => 
            {
                try
                {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    await s.UpdateMeasurementParam(id, dto, userId);
                    return Results.Ok();
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            }).RequireLabPers();
            apiGroup.MapPost("/measurements", async ([FromBody] CreateMeasurementDto dto, HttpContext httpContext, IMeasurementsService s) => 
            {
                try
                {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    var res = await s.CreateMeasurement(dto, userId);
                    return Results.Ok(res);
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            }).RequireLabPers();
            apiGroup.MapDelete("/measurements/{id}", (long id, IMeasurementsService s) => s.DeleteMeasurement(id)).RequireLabPers();
            apiGroup.MapPut("/measurements/{id}/toggle_reported", async (long id, HttpContext httpContext, IMeasurementsService s) => 
            {
                try
                {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    await s.ToggleReported(id, userId);
                    return Results.Ok();
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            }).RequireLabPers();
            apiGroup.MapPost("/measurements/{id}/tests", async (long id, [FromBody] AddMeasurementTestDto dto, HttpContext httpContext, IMeasurementsService s) => 
            {
                try
                {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    var res = await s.AddMeasurementTest(id, dto, userId);
                    return Results.Ok(res);
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            }).RequireLabPers();

            // Norms
            apiGroup.MapGet("/norms", (INormsService s) => s.GetAllNorms());
            apiGroup.MapGet("/norms/{id}", (long id, INormsService s) => s.GetNorm(id));
            apiGroup.MapPost("/norms", async ([FromBody] CreateNormDto dto, INormsService s) =>
            {
                try { return Results.Ok(await s.CreateNorm(dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/norms/{id}", async (long id, [FromBody] UpdateNormDto dto, INormsService s) =>
            {
                try { await s.UpdateNorm(id, dto); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/norms/{id}/toggle_obsolete", (long id, [FromBody] ToggleObsoleteDto dto, INormsService s) => s.ToggleObsolete(id, dto)).RequireQcPers();
            apiGroup.MapGet("/norms/{normId}/sops", (long normId, ISopsService s) => s.GetSopsByNorm(normId));

            // SOPs
            apiGroup.MapGet("/sops", (ISopsService s) => s.GetAllSops());
            apiGroup.MapGet("/sops/{id}", (long id, ISopsService s) => s.GetSop(id));
            apiGroup.MapPost("/sops", async ([FromBody] CreateSopWithVersionDto dto, ISopsService s) =>
            {
                try { return Results.Ok(await s.CreateSop(dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPost("/sops/{sopId}/versions", async (long sopId, [FromBody] UpdateSopVersionDto dto, ISopsService s) =>
            {
                try { return Results.Ok(await s.CreateSopVersion(sopId, dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/sop-versions/{versionId}", async (long versionId, [FromBody] UpdateSopVersionDto dto, ISopsService s) =>
            {
                try { await s.UpdateSopVersion(versionId, dto); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/sop-versions/{versionId}/activate", async (long versionId, ISopsService s) =>
            {
                try { await s.ActivateSopVersion(versionId); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();

            // Receptions
            apiGroup.MapGet("/receptions", (
                IReceptionsService s,
                HttpContext httpContext,
                [FromQuery] int page = 1,
                [FromQuery] int per_page = 15,
                [FromQuery] long? submitted_by = null,
                [FromQuery] long? type_id = null,
                [FromQuery] long? material_id = null,
                [FromQuery] string? report_submitted = null,
                [FromQuery] string? status = null,
                [FromQuery] int? submission_year = null,
                [FromQuery] int? submission_month = null) =>
            {
                long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                bool isLabPers = httpContext.User.IsInRole("LabPers");
                return s.GetAllReceptions(page, per_page, userId, isLabPers, submitted_by, type_id, material_id, report_submitted, status, submission_year, submission_month);
            });

            apiGroup.MapGet("/receptions/{id}", (long id, IReceptionsService s) => s.GetReception(id));
            apiGroup.MapGet("/receptions/{id}/applicable_forms", (long id, IReceptionsService s) => s.GetApplicableForms(id));
            apiGroup.MapPost("/receptions", ([FromBody] CreateReceptionDto dto, IReceptionsService s, HttpContext httpContext) => s.CreateReception(dto, AuthUtils.GetCurrentUserId(httpContext)));
            apiGroup.MapPut("/receptions/{id}", (long id, [FromBody] UpdateReceptionDto dto, IReceptionsService s, HttpContext httpContext) => s.UpdateReception(id, dto, AuthUtils.GetCurrentUserId(httpContext)));
            apiGroup.MapGet("/receptions/{id}/tests", (long id, IReceptionsService s) => s.GetReceptionTests(id));
            apiGroup.MapPut("/receptions/{id}/tests", (long id, [FromBody] UpdateReceptionTestsDto dto, IReceptionsService s) => s.UpdateReceptionTests(id, dto));
            apiGroup.MapPut("/receptions/{id}/submit", (long id, [FromBody] SubmitReceptionDto dto, IReceptionsService s, HttpContext httpContext) => s.SubmitReception(id, dto, AuthUtils.GetCurrentUserId(httpContext)));
            apiGroup.MapPut("/receptions/{id}/cancel_submission", (long id, IReceptionsService s) => s.CancelSubmission(id));
            apiGroup.MapPut("/receptions/{id}/receive", (long id, [FromBody] ReceiveReceptionDto dto, IReceptionsService s, HttpContext httpContext) => s.ReceiveReception(id, dto, AuthUtils.GetCurrentUserId(httpContext)));
            apiGroup.MapPut("/receptions/{id}/reject", (long id, [FromBody] RejectReceptionDto dto, IReceptionsService s, HttpContext httpContext) => s.RejectReception(id, dto, AuthUtils.GetCurrentUserId(httpContext)));
            apiGroup.MapGet("/receptions/{id}/reports", (long id, IReceptionsService s) => s.GetReceptionReports(id));
            apiGroup.MapPost("/receptions/{id}/create_report", async (long id, [FromBody] CreateReportDto dto, IReceptionsService s, HttpContext httpContext) =>
            {
                long userId = AuthUtils.GetCurrentUserId(httpContext);
                var clientIp = httpContext.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
                return Results.Ok(await s.CreateReport(id, dto, userId, clientIp));
            }).RequireLabPers();
            apiGroup.MapGet("/receptions/{id}/check_report_conflict", (long id, IReceptionsService s) => s.CheckReportConflict(id).ContinueWith(t => new { conflict = t.Result }));
            apiGroup.MapGet("/receptions/{id}/measurement_tests", (long id, IReceptionsService s) => s.GetReceptionMeasurementTests(id));
            apiGroup.MapGet("/receptions/{id}/measurement_params", (long id, IReceptionsService s) => s.GetReceptionMeasurementParams(id));
            apiGroup.MapGet("/receptions/{id}/preview", (long id, IReceptionsService s) => s.GetPreviewReport(id));
            apiGroup.MapPost("/receptions/{id}/submit_express_certificate", async (long id, [FromBody] ExpressCertificateDto dto, IReceptionsService s, HttpContext httpContext) =>
            {
                long userId = AuthUtils.GetCurrentUserId(httpContext);
                var clientIp = httpContext.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
                return Results.Ok(await s.SubmitExpressCertificate(id, dto, userId, clientIp));
            }).RequireQcPers();

            // Reception Types
            apiGroup.MapGet("/reception_types", (IReceptionsService s) => s.GetAllReceptionTypes());

            // Reports
            apiGroup.MapGet("/reports", (
                IReportsService s,
                [FromQuery] int page,
                [FromQuery] int pageSize,
                [FromQuery] long? receptionTypeId,
                [FromQuery] long? materialId,
                [FromQuery] int? submissionYear,
                [FromQuery] int? submissionMonth,
                HttpContext httpContext) =>
            {
                bool isLabOrQcPers = httpContext.User.IsInRole("LabPers") || httpContext.User.IsInRole("QcPers");
                return s.GetAllReports(page, pageSize, receptionTypeId, materialId, submissionYear, submissionMonth, isLabOrQcPers);
            });

            apiGroup.MapGet("/reports/export-excel", async (
                IReportsService s,
                [FromQuery] long? receptionTypeId,
                [FromQuery] long? materialId,
                [FromQuery] int? submissionYear,
                [FromQuery] int? submissionMonth,
                [FromQuery] int? loadedPages,
                HttpContext httpContext,
                [FromServices] IHttpClientFactory clientFactory) =>
            {
                try
                {
                    bool isLabOrQcPers = httpContext.User.IsInRole("LabPers") || httpContext.User.IsInRole("QcPers");
                    var excelBytes = await s.ExportReportsExcel(receptionTypeId, materialId, submissionYear, submissionMonth, loadedPages, 15, isLabOrQcPers, clientFactory);
                    if (excelBytes == null) return Results.NotFound();
                    return Results.File(excelBytes, "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "testing_reports.xlsx");
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            });
            apiGroup.MapGet("/reports/{id}", (long id, IReportsService s) => s.GetReport(id));
            apiGroup.MapGet("/reports/{id}/check_conflict", (long id, IReportsService s) => s.CheckReportConflict(id).ContinueWith(t => new { conflict = t.Result }));
            apiGroup.MapGet("/reports/{id}/pdf", async (long id, IReportsService s, [FromServices] IHttpClientFactory clientFactory) =>
            {
                var report = await s.GetReport(id);
                if (report == null) return Results.NotFound();

                var client = clientFactory.CreateClient();
                var baseUrl = Environment.GetEnvironmentVariable("PYTHON_REPORTING_URL") ?? Environment.GetEnvironmentVariable("REPORTING_SERVICE_URL") ?? "http://reporting_pdf:8000";
                baseUrl = baseUrl.Replace("/generate-report", "").TrimEnd('/');
                var pythonServiceUrl = $"{baseUrl}/testing-report-pdf";

                var payload = new { report };
                var response = await client.PostAsJsonAsync(pythonServiceUrl, payload);
                if (!response.IsSuccessStatusCode)
                {
                    var errContent = await response.Content.ReadAsStringAsync();
                    return Results.BadRequest(new { msg = $"Failed to generate PDF from reporting service: {errContent}" });
                }

                var pdfBytes = await response.Content.ReadAsByteArrayAsync();
                return Results.File(pdfBytes, "application/pdf", $"testing_report_{id}.pdf");
            });
            apiGroup.MapPut("/reports/{id}/cancel", async (long id, [FromBody] CancelReportDto dto, IReportsService s, HttpContext httpContext) =>
            {
                try
                {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    var clientIp = httpContext.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
                    await s.CancelReport(id, dto, userId, clientIp);
                    return Results.Ok();
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            }).RequireLabPers();

            // Specs
            apiGroup.MapGet("/specs", (ISpecsService s, HttpContext httpContext) => 
            {
                bool isQcPers = httpContext.User.IsInRole("QcPers");
                bool isLabOrQcPers = httpContext.User.IsInRole("LabPers") || isQcPers;
                return s.GetAllSpecs(isQcPers, isLabOrQcPers);
            });
            apiGroup.MapGet("/specs/{id}", (long id, ISpecsService s) => s.GetSpec(id));
            apiGroup.MapPost("/specs", ([FromBody] CreateSpecDto dto, ISpecsService s, HttpContext httpContext) => s.CreateSpec(dto, AuthUtils.GetCurrentUserId(httpContext))).RequireQcPers();
            apiGroup.MapPut("/specs/{id}", (long id, [FromBody] UpdateSpecDto dto, ISpecsService s, HttpContext httpContext) => s.UpdateSpec(id, dto, AuthUtils.GetCurrentUserId(httpContext))).RequireQcPers();
            apiGroup.MapPost("/specs/{id}/tests", (long id, [FromBody] CreateSpecTestDto dto, ISpecsService s) => s.AddSpecTest(id, dto)).RequireQcPers();
            apiGroup.MapPut("/specs/{id}/tests/{testId}/{keyIdx:int}", (long id, long testId, int keyIdx, [FromBody] UpdateSpecTestDto dto, ISpecsService s) => s.UpdateSpecTest(id, testId, keyIdx, dto)).RequireQcPers();
            apiGroup.MapPut("/specs/{id}/tests/{testId}", (long id, long testId, [FromBody] UpdateSpecTestDto dto, ISpecsService s) => s.UpdateSpecTest(id, testId, 0, dto)).RequireQcPers();
            apiGroup.MapDelete("/specs/{id}/tests/{testId}/{keyIdx:int}", (long id, long testId, int keyIdx, ISpecsService s) => s.DeleteSpecTest(id, testId, keyIdx)).RequireQcPers();
            apiGroup.MapDelete("/specs/{id}/tests/{testId}", (long id, long testId, ISpecsService s) => s.DeleteSpecTest(id, testId, 0)).RequireQcPers();
            apiGroup.MapDelete("/specs/{id}", (long id, ISpecsService s) => s.DeleteSpec(id)).RequireQcPers();
            apiGroup.MapPut("/specs/{id}/submit", async (long id, [FromBody] SpecActionDto dto, ISpecsService s, HttpContext httpContext) =>
            {
                try
                {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    var clientIp = httpContext.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
                    return Results.Ok(await s.SubmitSpec(id, dto, userId, clientIp));
                }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/specs/{id}/cancel", async (long id, [FromBody] SpecActionDto dto, ISpecsService s, HttpContext httpContext) =>
            {
                try
                {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    var clientIp = httpContext.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
                    await s.CancelSpec(id, dto, userId, clientIp);
                    return Results.Ok();
                }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPost("/specs/{id}/duplicate", async (long id, [FromBody] SpecActionDto dto, ISpecsService s, HttpContext httpContext) =>
            {
                try {
                    long userId = QCLab.Utils.AuthUtils.GetCurrentUserId(httpContext);
                    return Results.Ok(await s.DuplicateSpec(id, dto, userId));
                }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPost("/specs/validate-condition", async ([FromBody] string condition, ISpecsService s) =>
            {
                try
                {
                    await s.ValidateCondition(condition);
                    return Results.Ok();
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            }).RequireQcPers();
            apiGroup.MapGet("/specs/{id}/pdf", async (long id, ISpecsService s) =>
            {
                var pdfBytes = await s.GetSpecPdf(id);
                if (pdfBytes == null) return Results.NotFound();
                return Results.File(pdfBytes, "application/pdf", $"specification_{id}.pdf");
            });
            apiGroup.MapPost("/forms/validate-condition", async ([FromBody] string condition, IFormsService s) =>
            {
                try
                {
                    await s.ValidateCondition(condition);
                    return Results.Ok();
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            });

            // Tests
            apiGroup.MapGet("/tests", (ITestsService s) => s.GetAllTests());
            apiGroup.MapGet("/tests/certified_ids", (ITestsService s) => s.GetCertifiedTestIds());
            apiGroup.MapGet("/tests/certified_reference", (ITestsService s) => s.GetCertifiedReferenceTests());
            apiGroup.MapGet("/tests/{id}/certified_reference_values", (long id, string? requiredIdx, ITestsService s) =>
            {
                int[]? parsedIndices = null;
                if (!string.IsNullOrWhiteSpace(requiredIdx))
                {
                    parsedIndices = requiredIdx
                        .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                        .Select(part => int.TryParse(part, out var v) ? (int?)v : null)
                        .Where(v => v.HasValue)
                        .Select(v => v!.Value)
                        .Distinct()
                        .ToArray();
                }
                return s.GetCertifiedReferenceValues(id, parsedIndices);
            });
            apiGroup.MapGet("/tests/check_code_uniqueness", (ITestsService s, string code, long? id) => s.CheckCodeUniqueness(code, id).ContinueWith(t => new { is_unique = t.Result }));
            apiGroup.MapGet("/tests/{id}", (long id, ITestsService s) => s.GetTest(id));
            apiGroup.MapPost("/tests", ([FromBody] CreateTestDto dto, ITestsService s) => s.CreateTest(dto)).RequireQcPers();
            apiGroup.MapPut("/tests/reorder", ([FromBody] List<ReorderTestDto> dtos, ITestsService s) => s.ReorderTests(dtos)).RequireQcPers();
            apiGroup.MapPut("/tests/{id}", (long id, [FromBody] UpdateTestDto dto, ITestsService s) => s.UpdateTest(id, dto)).RequireQcPers();
            apiGroup.MapPut("/tests/{id}/toggle_obsolete", (long id, [FromBody] ToggleObsoleteDto dto, ITestsService s) => s.ToggleObsolete(id, dto)).RequireQcPers();
            apiGroup.MapGet("/tests/{id}/equipments", (long id, ITestsService s) => s.GetTestEquipments(id));
            apiGroup.MapPut("/tests/{id}/equipments", (long id, [FromBody] UpdateTestEquipmentsDto dto, ITestsService s) => s.UpdateTestEquipments(id, dto)).RequireQcPers();
            apiGroup.MapGet("/tests/{id}/reagents", (long id, ITestsService s) => s.GetTestReagents(id));
            apiGroup.MapPut("/tests/{id}/reagents", (long id, [FromBody] UpdateTestReagentsDto dto, ITestsService s) => s.UpdateTestReagents(id, dto)).RequireQcPers();

            // Units
            apiGroup.MapGet("/units", (IUnitsService s) => s.GetAllUnits());
            apiGroup.MapGet("/units/{id}", (long id, IUnitsService s) => s.GetUnit(id));
            apiGroup.MapPost("/units", async ([FromBody] CreateUnitDto dto, IUnitsService s) =>
            {
                try { return Results.Ok(await s.CreateUnit(dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();
            apiGroup.MapPut("/units/{id}", async (long id, [FromBody] UpdateUnitDto dto, IUnitsService s) =>
            {
                try { await s.UpdateUnit(id, dto); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireQcPers();

            // Users
            apiGroup.MapGet("/users", (IUsersService s) => s.GetAllUsers()).RequireAdmin();
            apiGroup.MapGet("/users-info", (IUsersService s) => s.GetUsersInfo());
            apiGroup.MapGet("/users/{id}", (long id, IUsersService s) => s.GetUser(id)).RequireAdmin();
            apiGroup.MapPost("/users", async ([FromBody] CreateUserDto dto, IUsersService s) =>
            {
                try { return Results.Ok(await s.CreateUser(dto)); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireAdmin();
            apiGroup.MapPut("/users/{id}", async (long id, [FromBody] UpdateUserDto dto, IUsersService s) =>
            {
                try { await s.UpdateUser(id, dto); return Results.Ok(); }
                catch (ArgumentException ex) { return Results.BadRequest(new { msg = ex.Message }); }
            }).RequireAdmin();
            apiGroup.MapPut("/users/{id}/toggle_obsolete", (long id, [FromBody] ToggleObsoleteDto dto, IUsersService s) => s.ToggleObsolete(id, dto)).RequireAdmin();
            apiGroup.MapPut("/users/{id}/reset_password", (long id, [FromBody] ResetPasswordDto dto, IUsersService s) => s.ResetPassword(id, dto)).RequireAdmin();

            // Electronic Signatures API
            apiGroup.MapGet("/signatures/{entityName}/{entityId}", async (string entityName, long entityId, ElectronicSignatureService s) =>
            {
                try { return Results.Ok(await s.VerifyEntitySignatureAsync(entityName, entityId)); }
                catch (Exception ex) { return Results.BadRequest(new { msg = ex.Message }); }
            });

            // Audit Logs API
            apiGroup.MapGet("/audit_logs", async (
                [FromQuery] int page = 1,
                [FromQuery] int pageSize = 15,
                [FromQuery] string? tableName = null,
                [FromQuery] string? action = null,
                [FromQuery] long? userId = null,
                [FromServices] QualityControlContext dbContext = null!) =>
            {
                var query = dbContext.AuditLogs
                    .Include(a => a.User)
                    .AsQueryable();

                if (!string.IsNullOrWhiteSpace(tableName))
                    query = query.Where(a => a.TableName.ToLower() == tableName.ToLower());

                if (!string.IsNullOrWhiteSpace(action))
                    query = query.Where(a => a.Action.ToUpper() == action.ToUpper());

                if (userId.HasValue)
                    query = query.Where(a => a.UserId == userId.Value);

                var totalCount = await query.CountAsync();
                var items = await query
                    .OrderByDescending(a => a.Timestamp)
                    .Skip((page - 1) * pageSize)
                    .Take(pageSize)
                    .Select(a => new AuditLogDto
                    {
                        Id = a.Id,
                        TableName = a.TableName,
                        RecordKeys = a.RecordKeys,
                        Action = a.Action,
                        OldData = a.OldData,
                        NewData = a.NewData,
                        ChangedFields = a.ChangedFields,
                        UserId = a.UserId,
                        UserTag = a.User != null ? a.User.Tag : $"User #{a.UserId}",
                        ReasonForChange = a.ReasonForChange,
                        Timestamp = a.Timestamp,
                        ClientIp = a.ClientIp
                    })
                    .ToListAsync();

                return Results.Ok(new PaginatedAuditLogsDto
                {
                    AuditLogs = items,
                    TotalCount = totalCount,
                    PageSize = pageSize,
                    CurrentPage = page
                });
            });

            // Value Types
            apiGroup.MapGet("/value_types", (ITestsService s) => s.GetAllValueTypes());

            // Test Structure Types
            apiGroup.MapGet("/test_structure_types", (ITestsService s) => s.GetAllTestStructureTypes());

            // Worksheet Playground
            apiGroup.MapPost("/worksheet/calculate", async ([FromBody] WorksheetCalculateRequestDto dto, IWorksheetService s) =>
            {
                try
                {
                    var calculated = await s.CalculateWorksheet(dto.Items);
                    return Results.Ok(calculated);
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            });

            apiGroup.MapPost("/worksheet/calculate-worksheet", async ([FromBody] CalculateWorksheetRequestDto dto, IWorksheetService s) =>
            {
                try
                {
                    var calculated = await s.CalculateWorksheet(dto.Items);
                    return Results.Ok(calculated);
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            });

            apiGroup.MapPost("/worksheet/calculate-values", async ([FromBody] WorksheetCalculateValuesRequestDto dto, IWorksheetService s) =>
            {
                try
                {
                    var calculated = await s.CalculateValues(dto.Items);
                    return Results.Ok(calculated);
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            });

            apiGroup.MapPost("/worksheet/calculate-conformity", async ([FromBody] WorksheetCalculateConformityRequestDto dto, IWorksheetService s) =>
            {
                try
                {
                    var calculated = await s.CalculateConformity(dto.Items);
                    return Results.Ok(calculated);
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            });

            apiGroup.MapPost("/worksheet/validate/formula", ([FromBody] WorksheetValidateFormulaRequestDto dto, IWorksheetService s) =>
            {
                try
                {
                    s.ValidateWorksheetFormula(dto.Formula, dto.CurrentCode, dto.IsArray, dto.Items);
                    return Results.Ok(new { valid = true });
                }
                catch (Exception ex)
                {
                    return Results.Ok(new { valid = false, msg = ex.Message });
                }
            });

            apiGroup.MapGet("/worksheet/importable-evals", async (IWorksheetService s) =>
            {
                try
                {
                    var evals = await s.GetImportableFormEvals();
                    return Results.Ok(evals);
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            });

            apiGroup.MapGet("/worksheet/import/{formEvalId}", async (long formEvalId, IWorksheetService s) =>
            {
                try
                {
                    var items = await s.ImportFormEval(formEvalId);
                    return Results.Ok(items);
                }
                catch (Exception ex)
                {
                    return Results.BadRequest(new { msg = ex.Message });
                }
            });

            app.Run();
        }
    }
}