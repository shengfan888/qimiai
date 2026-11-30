ARG API_IMAGE
ARG DOCKER_CLI_IMAGE=docker:28.5.1-cli@sha256:a35dae37a79d2b84ccf0100045aec5ab920e4cc8e84f9141d355da602f8af899
FROM ${DOCKER_CLI_IMAGE} AS docker-cli
FROM ${API_IMAGE} AS broker
USER 0
COPY --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker
COPY infra/preview/parser/protocol.py infra/preview/parser/broker.py /opt/fde-parser/
COPY apps/api/fde/ingestion/parser.py apps/api/fde/ingestion/pdf_renderer.py /opt/fde-parser/scripts/
ENV PYTHONDONTWRITEBYTECODE=1
WORKDIR /opt/fde-parser
ENTRYPOINT ["/usr/local/bin/python", "-u", "/opt/fde-parser/broker.py"]

FROM ${API_IMAGE} AS client
USER 0
COPY infra/preview/parser/protocol.py infra/preview/parser/client.py /opt/fde-parser-client/
COPY --chmod=0555 infra/preview/parser/bin/docker /opt/fde-parser-client/bin/docker
ENV PATH="/opt/fde-parser-client/bin:${PATH}"
USER 10001
