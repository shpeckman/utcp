module UTCP
  # Reaches manuals and tools over one kind of connection.
  #
  # Subclass it and `.register` it to support another `call_template_type`. Every client
  # gets its own instance.
  abstract class Protocol
    @@factories = {} of String => Proc(Protocol)

    # Makes new clients use the protocol the block creates for call templates of *type*.
    #
    # ```
    # UTCP::Protocol.register("grpc") { GRPCProtocol.new }
    # ```
    def self.register(type : String, &factory : -> Protocol) : Nil
      @@factories[type] = factory
    end

    protected def self.create_all : Hash(String, Protocol)
      @@factories.transform_values(&.call)
    end

    # Returns the manual that *template* points to.
    abstract def discover(template : CallTemplate, client : Client) : Manual

    # Calls *tool* through *template* and returns its result.
    #
    # Variables in *template* are already replaced, unlike in `Tool#call_template`.
    abstract def call(tool : Tool, template : CallTemplate, arguments : Hash(String, JSON::Any), client : Client) : JSON::Any

    # Yields each part of the result as it arrives; the whole result at once by default.
    def stream(tool : Tool, template : CallTemplate, arguments : Hash(String, JSON::Any), client : Client, &block : JSON::Any ->) : Nil
      block.call(call(tool, template, arguments, client))
    end

    # Returns the template fields in which variables are left alone.
    #
    # Credentials for generated tools stay references, so that tools never hold secrets.
    def literal_fields : Enumerable(String)
      {"auth_tools"}
    end

    # Releases connections and other resources.
    def close : Nil
    end
  end
end
