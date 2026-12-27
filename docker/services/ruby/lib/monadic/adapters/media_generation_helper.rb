require_relative '../utils/progress_broadcaster'
require_relative '../utils/stdin_fields'
require_relative '../utils/tool_image_utils'
require_relative '../utils/environment'
require_relative '../workbench/chat_output'

module MonadicHelper
  # Adapter for OpenAI function generate_image
  # Accepts keyword args from function call: operation, model, prompt, images, n, size, quality, output_format, background, output_compression
  def generate_image_with_openai(operation:, model:, prompt: nil, images: nil,
                     n: 1, size: "1024x1024", quality: nil,
                     output_format: nil, background: nil, output_compression: nil, input_fidelity: nil,
                     out_dir: nil, job_inputs: [], tries: nil)
    return JSON.generate({ success: false, message: "There is no chat folder to keep the image in." }) unless out_dir

    # tries: how many requests the run may send (1: none is sent again
    # after a failure); nil leaves it to the generator.
    # Each value is one --name=value argument (never read as another
    # option); the prompt goes on stdin (generator_command).
    # The run writes in the job folder the server made
    # (Monadic::Workbench::JobOutput), never at the top of the shared folder.
    options = { "operation" => operation, "model" => model, "count" => n.to_i, "size" => size, "quality" => quality,
                "format" => output_format, "background" => background,
                "compression" => (output_compression.to_i if output_compression && output_compression.to_i > 0),
                "fidelity" => input_fidelity, "out-dir" => out_dir, "tries" => tries }
    argv = generator_command("image_generator_openai.rb", options, "job-input" => job_inputs, "image" => images)

    Monadic::Utils::ProgressBroadcaster.with_progress(
      source: "ImageGeneratorOpenAI",
      label: "Generating image with #{model} (#{operation})"
    ) do
      send_command(command: argv, container: "ruby", log: false, stdin: Monadic::Utils::StdinFields.dump(prompt: prompt))
    end
  end


  # tries: how many requests the run may send (1: none is sent again after
  # a failure, with this model or another); nil leaves it to the generator.
  def generate_image_with_grok(prompt: "", aspect_ratio: nil, quality: nil, operation: "generate", images: nil, image_model: nil,
                              out_dir: nil, job_inputs: [], tries: nil)
    require 'json'
    return JSON.generate({ success: false, message: "There is no chat folder to keep the image in." }) unless out_dir

    # The run writes in the job folder the server made
    # (Monadic::Workbench::JobOutput), never at the top of the shared folder.
    options = { "operation" => (operation if operation && operation != "generate"), "aspect-ratio" => aspect_ratio,
                "quality" => quality, "model" => (image_model unless image_model.to_s.strip.empty?), "out-dir" => out_dir,
                "tries" => tries }
    command = generator_command("image_generator_grok.rb", options, "image" => (images if images.is_a?(Array)),
                                                                     "job-input" => job_inputs)

    # Use block form to get detailed stdout/stderr/status for better error reporting
    stdout = ""
    stderr = ""
    status = nil

    Monadic::Utils::ProgressBroadcaster.with_progress(
      source: "ImageGeneratorGrok",
      label: "Generating image with Grok (#{operation})"
    ) do
      send_command(command: command, container: "ruby", log: false,
                   stdin: Monadic::Utils::StdinFields.dump(prompt: prompt)) do |out, err, stat|
        stdout = out
        stderr = err
        status = stat
      end
    end

    # Extract JSON from stdout
    begin
      json_start = stdout.index('{')
      if json_start
        json_str = stdout[json_start..-1]
        parsed = JSON.parse(json_str)
        return JSON.generate(parsed)
      else
        return JSON.generate({
          success: false,
          message: "No valid JSON response from image generator",
          raw_stdout: stdout,
          raw_stderr: stderr
        })
      end
    rescue JSON::ParserError => e
      return JSON.generate({
        success: false,
        message: "Failed to parse image generator response: #{e.message}",
        raw_stdout: stdout,
        raw_stderr: stderr
      })
    end
  end

  # Adapter for xAI Grok Imagine video generation
  # Accepts keyword args: prompt, duration, aspect_ratio, resolution, image_path
  # In a chat, the video is saved in a run folder of the chat's folder and
  # shown on the work screen; without one, none is made.
  def generate_video_with_grok_imagine(prompt:, duration: nil, aspect_ratio: nil, resolution: nil,
                                       image_path: nil, max_wait: 420, session: nil, workbench: nil, item: nil,
                                       uploads: true)
    # Resolve the source image for image-to-video. Uploaded images live in the
    # session as a data URL and must be materialized to a file on the shared
    # volume for the CLI generator. Shared with the Veo path via ToolImageUtils.
    # If an upload exists but can't be materialized, surface the error instead
    # of silently downgrading to text-to-video.
    job = Monadic::Workbench::ChatOutput.run_folder(session: session, workbench: workbench,
                                                    app_name: session&.dig(:parameters, "app_name") || "VideoGeneratorGrok")
    return JSON.generate({ success: false, message: "There is no chat folder to keep the video in." }) unless job

    begin
      image_path = Monadic::Utils::ToolImageUtils.materialize_session_image(session, image_path: image_path, into: job,
                                                                            item: item, workbench: workbench,
                                                                            uploads: uploads)
    rescue Monadic::Utils::ToolImageUtils::ImageMaterializationError => e
      Monadic::Workbench::ChatOutput.drop_if_empty(job)
      return JSON.generate({ success: false, message: e.message })
    end


    options = { "duration" => (duration.to_i if duration), "aspect-ratio" => aspect_ratio, "resolution" => resolution,
                "max-wait" => max_wait.to_i, "out-dir" => job[:path] }
    has_image = image_path && !image_path.to_s.strip.empty?
    cmd = generator_command("video_generator_grok.rb", options, "image" => (has_image ? [image_path] : nil))
    Monadic::Utils::ToolImageUtils.remember_image(self, session, image_path) if has_image && uploads

    stdout = ""
    stderr = ""
    status = nil

    Monadic::Utils::ProgressBroadcaster.with_progress(
      source: "VideoGeneratorGrok",
      label: "Generating video with Grok Imagine"
    ) do
      send_command(command: cmd, container: "ruby", log: false,
                   stdin: Monadic::Utils::StdinFields.dump(prompt: prompt)) do |out, err, stat|
        stdout = out
        stderr = err
        status = stat
      end
    end

    begin
      json_start = stdout.index('{')
      if json_start
        json_str = stdout[json_start..-1]
        parsed = JSON.parse(json_str)

        if session && parsed["success"]
          session[:grok_last_video_request_id] = parsed["request_id"] if parsed["request_id"]
          session[:grok_last_video_filename] = parsed["filename"] if parsed["filename"]
        end
        taken = parsed["success"] && Monadic::Workbench::ChatOutput.take(job, parsed["filename"], workbench, "The video")
        parsed["path"], parsed["notice"] = taken.values_at(:path, :notice) if taken

        return JSON.generate(parsed)
      else
        return JSON.generate({
          success: false,
          message: "No valid JSON response from video generator",
          raw_stdout: stdout,
          raw_stderr: stderr
        })
      end
    rescue JSON::ParserError => e
      return JSON.generate({
        success: false,
        message: "Failed to parse video generator response: #{e.message}",
        raw_stdout: stdout,
        raw_stderr: stderr
      })
    ensure
      # Only the file this process wrote from an upload is removed; a name
      # the model or the session gave is never deleted.
      Monadic::Utils::ToolImageUtils.discard_materialized(image_path) if image_path
      Monadic::Workbench::ChatOutput.drop_if_empty(job)
    end
  end


  # An image by Meta's image model, in one request that is never sent again.
  def generate_image_with_meta(prompt:, operation: "generate", size: nil, out_dir: nil, job_inputs: [])
    return JSON.generate({ success: false, message: "There is no chat folder to keep the image in." }) unless out_dir

    command = generator_command("image_generator_meta.rb",
                                { "operation" => operation, "size" => size, "out-dir" => out_dir },
                                "job-input" => job_inputs)
    JSON.generate(generator_result(command, prompt: prompt, source: "ImageGeneratorMeta",
                                            label: "Generating image with Meta (#{operation})"))
  end

  # A video by Meta's video model, from the description and the image item
  # the call names (no other image), saved in a run folder of the chat's
  # folder and shown on the work screen.
  def generate_video_with_meta(prompt:, item: nil, duration: nil, aspect_ratio: nil, session: nil, workbench: nil)
    job = Monadic::Workbench::ChatOutput.run_folder(session: session, workbench: workbench,
                                                    app_name: session&.dig(:parameters, "app_name") || "ChatMeta")
    return JSON.generate({ success: false, message: "There is no chat folder to keep the video in." }) unless job

    image = Monadic::Utils::ToolImageUtils.materialize_session_image(session, image_path: nil, into: job, item: item,
                                                                              workbench: workbench, uploads: false)
    command = generator_command("video_generator_meta.rb",
                                { "duration" => duration, "aspect-ratio" => aspect_ratio, "out-dir" => job[:path] },
                                "image" => image.to_s.strip.empty? ? nil : [image])
    result = generator_result(command, prompt: prompt, source: "VideoGeneratorMeta", label: "Generating video with Meta")
    taken = result["success"] && Monadic::Workbench::ChatOutput.take(job, result["filename"], workbench, "The video")
    result["path"], result["notice"] = taken.values_at(:path, :notice) if taken
    JSON.generate(result)
  rescue Monadic::Utils::ToolImageUtils::ImageMaterializationError => e
    JSON.generate({ success: false, message: e.message })
  ensure
    Monadic::Utils::ToolImageUtils.discard_materialized(image) if image
    Monadic::Workbench::ChatOutput.drop_if_empty(job) if job
  end

  # What a generator script answered (its JSON, as a Hash).
  def generator_result(command, prompt:, source:, label:)
    stdout = ""
    Monadic::Utils::ProgressBroadcaster.with_progress(source: source, label: label) do
      send_command(command: command, container: "ruby", log: false,
                   stdin: Monadic::Utils::StdinFields.dump(prompt: prompt)) { |out, _err, _status| stdout = out.to_s }
    end
    JSON.parse(stdout[stdout.index("{")..].to_s)
  rescue JSON::ParserError, TypeError, ArgumentError
    { "success" => false, "message" => "The generator gave no answer that could be read" }
  end
  private :generator_result

  # The argv of a generator script: the script, the flag that has it read
  # its prompt from stdin, then each option given (not nil) as one
  # --name=value argument, and each value of a repeated option the same way.
  def generator_command(script, options, repeated = {})
    argv = [script, Monadic::Utils::StdinFields::FLAG]
    options.each { |name, value| argv << "--#{name}=#{value}" unless value.nil? }
    repeated.each { |name, values| Array(values).each { |value| argv << "--#{name}=#{value}" } }
    argv
  end
  private :generator_command

end
