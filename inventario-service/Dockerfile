FROM maven:3.9-eclipse-temurin-21 AS build
WORKDIR /src
COPY pom.xml .
RUN mvn -B -ntp dependency:go-offline
COPY src ./src
RUN mvn -B -ntp -DskipTests package

FROM eclipse-temurin:21-jre
WORKDIR /app
COPY --from=build /src/target/inventario-service-1.0.0.jar /app/service.jar
USER 65532:65532
EXPOSE 8082
ENTRYPOINT ["java", "-jar", "/app/service.jar"]
