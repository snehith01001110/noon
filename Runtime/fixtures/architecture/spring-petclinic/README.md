# spring-petclinic (N7)

A single-project Spring Boot application with both a Gradle build
(`settings.gradle`, `build.gradle`) and a Maven build (`pom.xml`) for the
same sources. Written from the pinned checkout's manifests, not from
extractor output.

- **One application:** `settings.gradle` names the root project and includes
  no modules; `build.gradle` applies `org.springframework.boot`, so the root
  project is an `application`.
- **No second entity from Maven:** a folder Gradle reads as a module isn't
  read again for Maven, so `pom.xml`'s `spring-petclinic` artifact (the same
  project) adds nothing.
- **No parent module:** `spring-boot-starter-parent` is a parent POM from
  outside the repository.
- **Scope:** declarations only; the Compose services in `docker-compose.yml`
  belong to the full tier, which this case doesn't check.
