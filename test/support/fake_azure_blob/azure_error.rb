# frozen_string_literal: true

module FakeAzureBlob
  # An error the way Azure answers it: a status, an error code and a message.
  # Raise it anywhere in the blob service and the client gets the matching error response.
  class AzureError < StandardError
    # The status and message Azure sends with each error code.
    ERRORS = {
      "AppendPositionConditionNotMet" => [ 412, "The append position condition specified was not met." ],
      "AuthenticationFailed" => [ 403, "Server failed to authenticate the request. Make sure the value of Authorization header is formed correctly including the signature." ],
      "AuthorizationFailure" => [ 403, "This request is not authorized to perform this operation." ],
      "AuthorizationPermissionMismatch" => [ 403, "This request is not authorized to perform this operation using this permission." ],
      "BlobAlreadyExists" => [ 409, "The specified blob already exists." ],
      "BlobNotFound" => [ 404, "The specified blob does not exist." ],
      "BlockCountExceedsLimit" => [ 409, "The committed block count cannot exceed the maximum limit of 50,000 blocks." ],
      "CannotVerifyCopySource" => [ 409, "Could not verify the copy source within the specified time." ],
      "ConditionNotMet" => [ 412, "The condition specified using HTTP conditional header(s) is not met." ],
      "ContainerAlreadyExists" => [ 409, "The specified container already exists." ],
      "ContainerNotFound" => [ 404, "The specified container does not exist." ],
      "DuplicateTagNames" => [ 400, "The tags specified contain duplicate names." ],
      "EmptyTagName" => [ 400, "The name of one of the tag key-value pairs is empty." ],
      "InternalError" => [ 500, "The server encountered an internal error. Please retry the request." ],
      "InvalidAuthenticationInfo" => [ 401, "Server failed to authenticate the request. Please refer to the information in the www-authenticate header." ],
      "InvalidBlobOrBlock" => [ 400, "The specified blob or block content is invalid." ],
      "InvalidBlobType" => [ 409, "The blob type is invalid for this operation." ],
      "InvalidBlockId" => [ 400, "The specified block ID is invalid. The block ID must be Base64-encoded." ],
      "InvalidBlockList" => [ 400, "The specified block list is invalid." ],
      "InvalidHeaderValue" => [ 400, "The value for one of the HTTP headers is not in the correct format." ],
      "InvalidMetadata" => [ 400, "The metadata specified is invalid. It has characters that are not permitted." ],
      "InvalidQueryParameterValue" => [ 400, "Value for one of the query parameters specified in the request URI is invalid." ],
      "InvalidRange" => [ 416, "The range specified is invalid for the current size of the resource." ],
      "InvalidResourceName" => [ 400, "The specifed resource name contains invalid characters." ],
      "InvalidTag" => [ 400, "The tags specified are invalid. It contains characters that are not permitted." ],
      "InvalidXmlDocument" => [ 400, "XML specified is not syntactically valid." ],
      "InvalidXmlNodeValue" => [ 400, "The value for one of the XML nodes is not in the correct format." ],
      "Md5Mismatch" => [ 400, "The MD5 value specified in the request did not match with the MD5 value calculated by the server." ],
      "MissingContentLengthHeader" => [ 411, "Content-Length HTTP header is missing." ],
      "MissingRequiredHeader" => [ 400, "An HTTP header that's mandatory for this request is not specified." ],
      "NoAuthenticationInformation" => [ 401, "Server failed to authenticate the request. Please refer to the information in the www-authenticate header." ],
      "OperationTimedOut" => [ 500, "Operation could not be completed within the specified time." ],
      "OutOfRangeInput" => [ 400, "One of the request inputs is out of range." ],
      "OutOfRangeQueryParameterValue" => [ 400, "One of the query parameters specified in the request URI is outside the permissible range." ],
      "RequestBodyTooLarge" => [ 413, "The request body is too large and exceeds the maximum permissible limit." ],
      "ResourceNotFound" => [ 404, "The specified resource does not exist." ],
      "ServerBusy" => [ 503, "The server is currently unable to receive requests. Please retry your request." ],
      "TagsHeaderInvalidFormat" => [ 400, "The x-ms-tags header is formatted incorrectly." ],
      "TagsTooLarge" => [ 400, "The tags specified exceed the maximum permissible limit." ],
      "UnsupportedHttpVerb" => [ 405, "The resource doesn't support specified Http Verb." ],
    }

    attr_reader :status, :code, :headers, :details, :early

    # details are extra elements of the XML body, e.g. { "AuthenticationErrorDetail" => "..." }
    # early: Azure refused the request before the blob service read it, so the answer misses some headers.
    # :authentication for a wrong signature or date, :query for an invalid timeout or comp.
    def initialize(code, status: nil, message: nil, headers: {}, details: {}, early: nil)
      default_status, default_message = ERRORS.fetch(code) { [ 500, code ] }
      super(message || default_message)
      @code = code
      @status = status || default_status
      @headers = headers
      @details = details
      @early = early
    end
  end
end
