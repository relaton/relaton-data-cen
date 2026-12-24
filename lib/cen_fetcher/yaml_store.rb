# frozen_string_literal: true

require "fileutils"

module CenFetcher
  # Single place that owns YAML I/O for the data/ directory: encoding,
  # location resolution and the idempotency policy, round-trip serialization
  # through the CEN-flavored Item (the OMG/EVS fetcher shape).
  class YamlStore
    def initialize(dir)
      @dir = File.expand_path(dir)
      FileUtils.mkdir_p(@dir)
    end

    def write(name, yaml, overwrite: true)
      path = path_for(name)
      return false if File.exist?(path) && !overwrite

      File.write(path, yaml, encoding: "UTF-8")
      true
    end

    def read(name)
      path = path_for(name)
      return unless File.exist?(path)

      YAML.safe_load(File.read(path, encoding: "UTF-8"),
                     permitted_classes: [Date, Time],
                     aliases: true)
    rescue Psych::SyntaxError
      nil
    end

    # @return [String, nil] the raw YAML text, or nil when absent
    def read_raw(name)
      path = path_for(name)
      return unless File.exist?(path)

      File.read(path, encoding: "UTF-8")
    end

    def delete(name)
      path = path_for(name)
      File.delete(path) if File.exist?(path)
    end

    def exist?(name)
      File.exist?(path_for(name))
    end

    # @return [Array<String>] the file names (without extension) under data/
    def names
      Dir[File.join(@dir, "*.yaml")].sort.map { |p| File.basename(p, ".yaml") }
    end

    def path_for(name)
      name = name.to_s.sub(/\.yaml\z/, "")
      File.join(@dir, "#{name}.yaml")
    end
  end
end
