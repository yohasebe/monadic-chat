# frozen_string_literal: true

require "open3"
require "tmpdir"
require "yaml"
require_relative "../../spec_helper"

# JupyterLab is started with the extensions the Python image installs
# (Plotly's renderer, widgets): core mode would leave them out, and a Plotly
# chart in a notebook would show nothing.
RSpec.describe "run_jupyter.sh" do
  let(:script) do
    File.read(File.expand_path("../../../../python/scripts/utilities/run_jupyter.sh", __dir__))
  end

  it "starts JupyterLab with the installed extensions" do
    start = script.lines.find { |line| line.include?("jupyter lab ") }
    expect(start).to include("--port=")
    expect(script).not_to include("--core-mode")
  end

  it "asks for a token, given in the environment and not on the command line" do
    start = script[/JUPYTER_TOKEN=.*?&$/m]
    expect(start).to start_with('JUPYTER_TOKEN=$(cat "$TOKEN_FILE") jupyter lab ')
    expect(script).not_to match(/token=''|password=''|--\S*token/i)
  end

  it "publishes its port only with the install option, on this machine" do
    folder = File.expand_path("../../../../python", __dir__)
    ports = lambda do |name|
      YAML.safe_load_file(File.join(folder, name), aliases: true).dig("services", "python_service", "ports")
    end
    expect(ports.call("compose.yml")).to be_nil
    expect(ports.call("compose.jupyterlab.yml")).to eq(["127.0.0.1:8889:8889"])
  end

  describe "what the console says (monadic.sh)" do
    let(:run_jupyter) do
      File.read(File.expand_path("../../../../../monadic.sh", __dir__))[/^run_jupyter\(\) \{.*?^\}/m]
    end

    def said(result)
      Dir.mktmpdir do |dir|
        docker = File.join(dir, "docker")
        File.write(docker, "#!/bin/sh\n[ \"$1\" = ps ] && { echo monadic-chat-python-container; exit 0; }\nexit #{result}\n")
        File.chmod(0o755, docker)
        Open3.capture2e({ "DOCKER" => docker }, "bash", "-c", "start_docker_compose() { :; }\n#{run_jupyter}\nrun_jupyter run")
      end
    end

    it "tells a container that needs a rebuild from a start that failed" do
      { 0 => "jupyterRunning", 3 => "jupyterNotInstalled", 1 => "jupyterFailed" }.each do |result, key|
        out, status = said(result)
        expect(out).to include("console.#{key}'"), "exit #{result}"
        expect(status.success?).to be(result.zero?)
      end
    end
  end
end
