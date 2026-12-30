# frozen_string_literal: true

module R3x
  module Workflow
    module PackLoader
      extend self
      extend R3x::Concerns::Logger

      WORKFLOW_ENTRYPOINT_FILENAME = "workflow.rb".freeze
      DISABLE_PRAGMA_PREFIX = "# r3x:disable".freeze
      PRAGMA_SCAN_LINES = 20
      MUTEX = Mutex.new

      def load!(rebuild_registry: false)
        paths = workflow_paths
        entrypoints = workflow_files(paths)
        validate_workflow_catalog!(paths, entrypoints)
        validate_unique_enabled_workflow_classes!(entrypoints)

        MUTEX.synchronize do
          return if Registry.loaded? && !rebuild_registry

          loaded = []

          entrypoints.each do |entrypoint|
            if disabled_workflow?(entrypoint)
              Rails.logger.tagged("r3x.workflow_entrypoint=#{entrypoint}") { logger.info "Skipping disabled workflow entrypoint" }
              next
            end

            workflow_class = load_entrypoint!(entrypoint)
            loaded << workflow_class

            Rails.logger.tagged(R3x::Log.tag(R3x::Log::WORKFLOW_KEY_TAG, workflow_class.workflow_key)) do
              logger.info "Loaded workflow class=#{workflow_class.name} entrypoint=#{entrypoint}"
            end
          rescue => e
            Rails.logger.tagged("r3x.workflow_entrypoint=#{entrypoint}") do
              logger.error "Workflow load failed error_class=#{e.class} error_message=#{e.message}"
            end

            raise
          end

          R3x::Workflow::Registry.replace!(loaded)
          logger.info "Loaded #{loaded.size} workflow packs"
        end
      end

      def load_entrypoint!(entrypoint)
        full_path = File.expand_path(entrypoint)
        require full_path

        class_name = workflow_class_name_for(full_path)
        workflow_class = class_name.safe_constantize
        if Class === workflow_class && workflow_class < R3x::Workflow::Base && workflow_class.name == class_name
          source_file = Object.const_source_location(class_name).first
          return workflow_class if File.identical?(source_file, full_path)
        end

        raise ArgumentError, "Expected #{full_path} to define #{class_name} < R3x::Workflow::Base"
      end

      def disabled_workflow?(entrypoint)
        File.foreach(entrypoint).take(PRAGMA_SCAN_LINES).any? { |line| line.strip.start_with?(DISABLE_PRAGMA_PREFIX) }
      end

      def workflow_files(paths = workflow_paths)
        paths.flat_map do |base|
          next [] unless File.directory?(base)

          files = []
          root_workflow = File.join(base, WORKFLOW_ENTRYPOINT_FILENAME)
          files << root_workflow if File.file?(root_workflow)

          Dir.foreach(base) do |entry|
            next if entry.start_with?(".")

            workflow_file = File.join(base, entry, WORKFLOW_ENTRYPOINT_FILENAME)
            files << workflow_file if File.file?(workflow_file)
          end

          files
        end.uniq
      end

      private

      def workflow_class_name_for(entrypoint_file)
        dir_name = File.basename(File.dirname(entrypoint_file))
        "Workflows::#{dir_name.camelize}"
      end

      def workflow_paths
        R3x::Env.fetch!("R3X_WORKFLOW_PATHS")
          .split(File::PATH_SEPARATOR)
          .filter_map { |path| path.strip.presence }
          .map { |path| File.expand_path(path) }
          .uniq
      end

      def validate_workflow_catalog!(paths, entrypoints)
        raise ArgumentError, "R3X_WORKFLOW_PATHS contains no paths" if paths.empty?

        missing_paths = paths.reject { |path| File.directory?(path) }
        if missing_paths.any?
          raise ArgumentError, "R3X_WORKFLOW_PATHS contains missing directories: #{missing_paths.join(', ')}"
        end

        return if entrypoints.any?

        raise ArgumentError, "R3X_WORKFLOW_PATHS contains no workflow.rb entrypoints"
      end

      def validate_unique_enabled_workflow_classes!(entrypoints)
        duplicate_classes = entrypoints
          .reject { |entrypoint| disabled_workflow?(entrypoint) }
          .group_by { |entrypoint| workflow_class_name_for(entrypoint) }
          .select { |_class_name, paths| paths.many? }
        return if duplicate_classes.empty?

        details = duplicate_classes.map { |class_name, paths| "#{class_name}: #{paths.join(', ')}" }
        raise ArgumentError, "R3X_WORKFLOW_PATHS contains duplicate enabled workflow classes: #{details.join('; ')}"
      end
    end
  end
end
