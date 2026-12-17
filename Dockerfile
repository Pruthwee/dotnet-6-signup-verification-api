# Build stage: ASP.NET Core 6.0 Web API (WebApi.csproj), published self-contained for linux-x64
# because the job's runtime base image (dotnet/runtime) has no ASP.NET Core shared framework.
FROM mcr.microsoft.com/dotnet/sdk:6.0 AS build
WORKDIR /src

COPY WebApi.csproj ./
RUN dotnet restore WebApi.csproj -r linux-x64

COPY . .
RUN dotnet publish WebApi.csproj -c Release -r linux-x64 --self-contained true -o /app/publish \
    && mkdir -p /data

# Runtime stage
FROM mcr.microsoft.com/dotnet/runtime:6.0 AS final
WORKDIR /app

ENV ASPNETCORE_URLS=http://+:8080 \
    ASPNETCORE_ENVIRONMENT=Production \
    DOTNET_RUNNING_IN_CONTAINER=true \
    DOTNET_gcServer=0 \
    DOTNET_GCHeapHardLimitPercent=75 \
    DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 \
    LANG=C.UTF-8 \
    TZ=UTC \
    ConnectionStrings__WebApiDatabase="Data Source=/data/WebApiDatabase.db"

COPY --from=build --chown=10001:10001 /app/publish ./
COPY --from=build --chown=10001:10001 /data /data

EXPOSE 8080

# non-root user (numeric, so Kubernetes can verify runAsNonRoot)
USER 10001:10001

# exec form: the application is PID 1 and receives SIGTERM for a graceful shutdown
ENTRYPOINT ["./WebApi"]
