using CommunicationProfiler.Messaging.Application.Interfaces;
using CommunicationProfiler.Messaging.API.Validations;
using CommunicationProfiler.Messaging.Infrastructure.Configuration;
using CommunicationProfiler.Messaging.Infrastructure.Email;
using FluentValidation;
using FluentValidation.AspNetCore;
using Microsoft.OpenApi;

namespace CommunicationProfiler.Messaging.API
{
    public class Program
    {
        private const string CorsAllowedOriginHostsSection = "Cors:AllowedOriginHosts";
        private const string CorsPolicyName = "ConfiguredOrigins";

        public static void Main(string[] args)
        {
            var builder = WebApplication.CreateBuilder(args);

            // Add services to the container.
            builder.Services.AddAuthorization();
            builder.Services.AddControllers();
            var allowedOriginHosts = builder.Configuration
                .GetSection(CorsAllowedOriginHostsSection)
                .Get<string[]>() ?? Array.Empty<string>();

            builder.Services.AddCors(options =>
            {
                options.AddPolicy(CorsPolicyName, policy =>
                {
                    policy
                        .SetIsOriginAllowed(origin =>
                        {
                            if (!Uri.TryCreate(origin, UriKind.Absolute, out var uri)) return false;

                            for (var i = 0; i < allowedOriginHosts.Length; i++)
                            {
                                if (string.Equals(uri.Host, allowedOriginHosts[i], StringComparison.OrdinalIgnoreCase)) return true;
                            }

                            return false;
                        })
                        .AllowAnyHeader()
                        .AllowAnyMethod();
                });
            });
            builder.Services.AddEndpointsApiExplorer();
            builder.Services.AddSwaggerGen(options =>
            {
                options.SwaggerDoc("v1", new OpenApiInfo
                {
                    Title = "CommunicationProfiler Messaging API",
                    Version = "v1",
                    Description = "Endpoints for sending feedback messages."
                });
            });
            builder.Services.AddFluentValidationAutoValidation();
            builder.Services.AddFluentValidationClientsideAdapters();
            builder.Services.AddValidatorsFromAssemblyContaining<FeedbackRequestValidator>();
            builder.Services.Configure<SmtpOptions>(
                builder.Configuration.GetSection(SmtpOptions.SectionName));
            builder.Services.AddTransient<IFeedbackEmailService, SmtpFeedbackEmailService>();

            var app = builder.Build();

            // Configure the HTTP request pipeline.
            if (app.Environment.IsDevelopment())
            {
                app.UseSwagger();
                app.UseSwaggerUI(options =>
                {
                    options.SwaggerEndpoint("/swagger/v1/swagger.json", "CommunicationProfiler Messaging API v1");
                });
            }
            app.UseHttpsRedirection();
            app.UseCors(CorsPolicyName);

            app.UseAuthorization();
            app.MapControllers();

            app.Run();
        }
    }
}
