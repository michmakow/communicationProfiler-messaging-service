using CommunicationProfiler.Messaging.API.Requests;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;

namespace CommunicationProfiler.Messaging.API.Controllers;

[ApiController]
[Route("api/[controller]")]
public sealed class LoginController : ControllerBase
{
    private static readonly HashSet<long> AllowedNumbers = new()
    {
        1001,
        1002
    };

    [HttpPost]
    [ProducesResponseType(StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status400BadRequest)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public IActionResult Login([FromBody] LoginRequest request)
    {
        if (request is null || request.Number <= 0)
        {
            return BadRequest();
        }

        return AllowedNumbers.Contains(request.Number) ? Ok() : Unauthorized();
    }
}
