module UTCP
  # Ranks tools by the words a query shares with their tags and descriptions.
  struct TagSearch
    include JSON::Serializable

    getter tool_search_strategy_type : String = "tag_and_description_word_match"
    getter description_weight : Float64 = 1.0
    getter tag_weight : Float64 = 3.0

    def initialize(@description_weight : Float64 = 1.0, @tag_weight : Float64 = 3.0)
    end

    protected def after_initialize
      return if @tool_search_strategy_type == "tag_and_description_word_match"
      raise ConfigurationError.new("Unknown search strategy #{@tool_search_strategy_type.inspect}")
    end

    # Returns up to *limit* of *tools*, best match first.
    #
    # Tools without a match come last. With *tags*, only tools having one of them are returned.
    def search(tools : Array(Tool), query : String, limit : Int32 = 10, tags : Enumerable(String)? = nil) : Array(Tool)
      raise ArgumentError.new("Negative limit: #{limit}") if limit < 0
      wanted = tags.try(&.map(&.downcase).to_set)
      tools = tools.select(&.tags.any? { |tag| wanted.includes?(tag.downcase) }) if wanted && !wanted.empty?
      query = query.downcase
      words = words(query)
      tools.sort_by { |tool| -score(tool, query, words) }.first(limit)
    end

    private def score(tool : Tool, query : String, words : Set(String)) : Float64
      tagged = tool.tags.count do |tag|
        tag = tag.downcase
        query.includes?(tag) || words(tag).intersects?(words)
      end
      described = words(tool.description.downcase).count { |word| word.size > 2 && words.includes?(word) }
      tagged * @tag_weight + described * @description_weight
    end

    private def words(text : String) : Set(String)
      text.scan(/\w+/).map(&.[0]).to_set
    end
  end
end
