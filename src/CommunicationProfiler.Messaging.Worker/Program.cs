using Microsoft.Extensions.Hosting;

namespace CommunicationProfiler.Messaging.Worker;

public class Program
{
    public static async Task Main(string[] args)
    {
        var builder = Host.CreateApplicationBuilder(args);
        var host = builder.Build();
        await host.RunAsync();
    }
}
