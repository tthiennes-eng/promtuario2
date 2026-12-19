using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Design;
using Npgsql;

namespace DentalClinic.Infrastructure.Persistence;

/// <summary>
/// Factory de design-time para geração e inspeção de migrations via dotnet-ef
/// sem exigir credenciais reais em appsettings ou conexão ativa ao PostgreSQL.
/// </summary>
public sealed class ApplicationDbContextFactory : IDesignTimeDbContextFactory<ApplicationDbContext>
{
    public ApplicationDbContext CreateDbContext(string[] args)
    {
        var connectionString = Environment.GetEnvironmentVariable("CONNECTION_STRING")
            ?? "Host=localhost;Port=5432;Database=dentalclinic_design;Username=postgres;Password=design_only_placeholder";

        var dataSourceBuilder = new NpgsqlDataSourceBuilder(connectionString);
        dataSourceBuilder.EnableDynamicJson();
        var dataSource = dataSourceBuilder.Build();

        var optionsBuilder = new DbContextOptionsBuilder<ApplicationDbContext>();
        optionsBuilder.UseNpgsql(dataSource);
        return new ApplicationDbContext(optionsBuilder.Options);
    }
}
